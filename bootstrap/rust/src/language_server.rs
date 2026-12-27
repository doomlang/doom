//! Minimal stdio LSP server for full-document synchronization.
use std::{
    collections::{BTreeMap, HashMap},
    io::{self, BufRead, Read, Write},
    path::PathBuf,
};

use serde_json::{Value, json};

use crate::{
    formatter,
    project::{self, ProjectError},
    source::{MAX_SOURCE_BYTES, Sources},
};

const MAX_HEADERS: u64 = 8192;
const MAX_MESSAGE: usize = 4 * MAX_SOURCE_BYTES;
const MAX_DOCUMENTS: usize = 32;

pub(crate) fn run() -> Result<i32, String> {
    serve(io::stdin().lock(), io::stdout().lock()).map_err(|error| error.to_string())
}

#[derive(Default)]
struct Workspace {
    documents: BTreeMap<String, Document>,
    overlays: HashMap<PathBuf, String>,
}

struct Document {
    path: PathBuf,
    version: i64,
}

fn serve(mut input: impl BufRead, mut output: impl Write) -> io::Result<i32> {
    let mut workspace = Workspace::default();
    let mut initialized = false;
    let mut shutdown = false;
    while let Some(frame) = read_frame(&mut input)? {
        let Ok(message) = serde_json::from_slice::<Value>(&frame) else {
            send(
                &mut output,
                &json!({"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}),
            )?;
            continue;
        };
        let method = message["method"].as_str().unwrap_or("");
        let params = &message["params"];
        if let Some(id) = message.get("id").filter(|_| !method.is_empty()) {
            let response = match method {
                "initialize" if !initialized => {
                    initialized = true;
                    Ok(json!({
                        "capabilities": {
                            "positionEncoding": "utf-16",
                            "textDocumentSync": { "openClose": true, "change": 1 },
                            "documentFormattingProvider": true
                        },
                        "serverInfo": { "name": "doom", "version": env!("CARGO_PKG_VERSION") }
                    }))
                }
                _ if !initialized => Err((-32002, "server not initialized")),
                _ if shutdown => Err((-32600, "server is shut down")),
                "shutdown" => {
                    shutdown = true;
                    Ok(Value::Null)
                }
                "textDocument/formatting" => workspace.format(params),
                _ => Err((-32601, "method not supported")),
            };
            let message = match response {
                Ok(result) => json!({"jsonrpc": "2.0", "id": id, "result": result}),
                Err((code, message)) => {
                    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
                }
            };
            send(&mut output, &message)?;
        } else if method == "exit" {
            return Ok(i32::from(!shutdown));
        } else if initialized && !shutdown && workspace.update(method, params, &mut output)? {
            for (uri, document) in &workspace.documents {
                workspace.diagnostics(uri, document, &mut output)?;
            }
        }
    }
    Ok(i32::from(!shutdown))
}

impl Workspace {
    fn update(&mut self, method: &str, params: &Value, out: &mut impl Write) -> io::Result<bool> {
        let Some(uri) = params["textDocument"]["uri"].as_str() else {
            return Ok(false);
        };
        match method {
            "textDocument/didOpen" => {
                let Some(path) = url::Url::parse(uri)
                    .ok()
                    .and_then(|url| url.to_file_path().ok())
                    .and_then(|path| project::overlay_path(&path).ok())
                    .filter(|path| path.extension().is_some_and(|ext| ext == "dm"))
                else {
                    return Ok(false);
                };
                if self.overlays.contains_key(&path) || self.documents.len() >= MAX_DOCUMENTS {
                    return Ok(false);
                }
                let Some((text, version)) = params["textDocument"]["text"]
                    .as_str()
                    .zip(params["textDocument"]["version"].as_i64())
                else {
                    return Ok(false);
                };
                self.overlays.insert(path.clone(), bounded_text(text));
                self.documents
                    .insert(uri.into(), Document { path, version });
                Ok(true)
            }
            "textDocument/didChange" => {
                let Some(document) = self.documents.get_mut(uri) else {
                    return Ok(false);
                };
                let Some(version) = params["textDocument"]["version"]
                    .as_i64()
                    .filter(|&version| version > document.version)
                else {
                    return Ok(false);
                };
                let Some(changes) = params["contentChanges"].as_array() else {
                    return Ok(false);
                };
                let [change] = changes.as_slice() else {
                    return Ok(false);
                };
                let Some(text) = change["text"]
                    .as_str()
                    .filter(|_| change.get("range").is_none())
                else {
                    return Ok(false);
                };
                self.overlays
                    .insert(document.path.clone(), bounded_text(text));
                document.version = version;
                Ok(true)
            }
            "textDocument/didClose" => {
                let Some(document) = self.documents.remove(uri) else {
                    return Ok(false);
                };
                self.overlays.remove(&document.path);
                publish(out, uri, None, &[])?;
                Ok(true)
            }
            _ => Ok(false),
        }
    }

    fn diagnostics(&self, uri: &str, document: &Document, out: &mut impl Write) -> io::Result<()> {
        let mut sources = Sources::default();
        let text = &self.overlays[&document.path];
        let diagnostics =
            match project::check_with_overlays(&mut sources, &document.path, &self.overlays) {
                Ok(_) => Vec::new(),
                Err(ProjectError::Diagnostics(errors)) => errors
                    .into_iter()
                    .map(|error| {
                        // A fresh project load always assigns file zero to its entry.
                        if error.span.file.0 == 0 {
                            diagnostic(
                                text,
                                error.span.start as usize,
                                error.span.end as usize,
                                &error.message,
                            )
                        } else {
                            diagnostic(text, 0, 0, &sources.render(&error))
                        }
                    })
                    .collect(),
                Err(error) => vec![diagnostic(text, 0, 0, &error.render(&sources))],
            };
        publish(out, uri, Some(document.version), &diagnostics)
    }

    fn format(&self, params: &Value) -> Result<Value, (i32, &'static str)> {
        let document = params["textDocument"]["uri"]
            .as_str()
            .and_then(|uri| self.documents.get(uri))
            .ok_or((-32602, "expected an open DOOM document"))?;
        let width = params["options"]["tabSize"]
            .as_u64()
            .filter(|&size| (1..=16).contains(&size))
            .ok_or((-32602, "expected tabSize from 1 to 16"))?;
        let indent = match params["options"]["insertSpaces"].as_bool() {
            Some(true) => " ".repeat(width as usize),
            Some(false) => "\t".into(),
            None => return Err((-32602, "expected insertSpaces")),
        };
        let text = &self.overlays[&document.path];
        let mut sources = Sources::default();
        let source = sources
            .add(&document.path, text.clone())
            .map_err(|_| (-32602, "source exceeds 1 MiB"))?;
        let Ok(formatted) = formatter::format(source, &indent) else {
            // Diagnostics are published independently from formatting requests.
            return Ok(json!([]));
        };
        if formatted == *text {
            return Ok(json!([]));
        }
        Ok(json!([{"range": range(text, 0, text.len()), "newText": formatted}]))
    }
}

fn bounded_text(text: &str) -> String {
    // Keep an oversized sentinel so the source loader reports the correct error.
    if text.len() > MAX_SOURCE_BYTES {
        return " ".repeat(MAX_SOURCE_BYTES + 1);
    }
    text.into()
}

fn diagnostic(text: &str, start: usize, end: usize, message: &str) -> Value {
    json!({"range": range(text, start, end), "severity": 1, "source": "doom", "message": message})
}

fn range(text: &str, start: usize, end: usize) -> Value {
    json!({"start":position(text, start),"end":position(text, end)})
}

fn position(text: &str, offset: usize) -> Value {
    let mut offset = offset.min(text.len());
    while !text.is_char_boundary(offset) {
        offset -= 1;
    }
    let bytes = text.as_bytes();
    let mut line = 0;
    let mut line_start = 0;
    let mut index = 0;
    while index < offset {
        match bytes[index] {
            b'\r' if bytes.get(index + 1) == Some(&b'\n') => {
                if index + 1 == offset {
                    // The position between CR and LF is the prior line end.
                    offset = index;
                    break;
                }
                index += 2;
                line += 1;
                line_start = index;
            }
            b'\r' | b'\n' => {
                index += 1;
                line += 1;
                line_start = index;
            }
            _ => index += 1,
        }
    }
    let character = text[line_start..offset].encode_utf16().count();
    json!({"line": line, "character": character})
}

fn publish(
    out: &mut impl Write,
    uri: &str,
    version: Option<i64>,
    diagnostics: &[Value],
) -> io::Result<()> {
    let mut params = json!({"uri": uri, "diagnostics": diagnostics});
    if let Some(version) = version {
        params["version"] = json!(version);
    }
    send(
        out,
        &json!({"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":params}),
    )
}

fn read_frame(input: &mut impl BufRead) -> io::Result<Option<Vec<u8>>> {
    let mut headers = input.take(MAX_HEADERS);
    let mut length = None;
    loop {
        let mut line = String::new();
        if headers.read_line(&mut line)? == 0 {
            return if headers.limit() == MAX_HEADERS {
                Ok(None)
            } else {
                Err(invalid_frame())
            };
        }
        if line == "\r\n" {
            break;
        }
        let (key, value) = line
            .strip_suffix("\r\n")
            .and_then(|line| line.split_once(':'))
            .ok_or_else(invalid_frame)?;
        if key.eq_ignore_ascii_case("Content-Length") {
            if length.is_some() {
                return Err(invalid_frame());
            }
            length = Some(
                value
                    .trim()
                    .parse::<usize>()
                    .ok()
                    .filter(|&length| length <= MAX_MESSAGE)
                    .ok_or_else(invalid_frame)?,
            );
        }
    }
    let mut bytes = vec![0; length.ok_or_else(invalid_frame)?];
    input.read_exact(&mut bytes)?;
    Ok(Some(bytes))
}

fn invalid_frame() -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, "invalid LSP message framing")
}

fn send(out: &mut impl Write, message: &Value) -> io::Result<()> {
    let bytes = serde_json::to_vec(message).map_err(io::Error::other)?;
    write!(out, "Content-Length: {}\r\n\r\n", bytes.len())?;
    out.write_all(&bytes)?;
    out.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn translates_utf16_offsets_across_line_endings() {
        let text = "😀\r\nδ\rZ\n";
        assert_eq!(position(text, 4), json!({"line":0,"character":2}));
        assert_eq!(position(text, 5), json!({"line":0,"character":2}));
        assert_eq!(position(text, 6), json!({"line":1,"character":0}));
        assert_eq!(position(text, 9), json!({"line":2,"character":0}));
        assert_eq!(position(text, text.len()), json!({"line":3,"character":0}));
    }

    #[test]
    fn rejects_oversized_and_duplicate_content_lengths() {
        for input in [
            "Content-Length: 4194305\r\n\r\n",
            "Content-Length: 0\r\nContent-Length: 0\r\n\r\n",
        ] {
            assert_eq!(
                read_frame(&mut input.as_bytes()).unwrap_err().kind(),
                io::ErrorKind::InvalidData
            );
        }
    }
}
