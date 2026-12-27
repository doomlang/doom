use std::{
    io::{BufRead, Cursor, Read, Write},
    process::{Command, Stdio},
};

use serde_json::{Value, json};

#[test]
fn language_server_checks_unsaved_imports_and_formats_documents() {
    let dir = tempfile::tempdir().unwrap();
    let main = url::Url::from_file_path(dir.path().join("main space.dm")).unwrap();
    let helper = url::Url::from_file_path(dir.path().join("helper.dm")).unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("lsp")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let main_text =
        "import { value } from \"./helper\";\nfunction main(): i32 {\nreturn value();\n}";
    let invalid = "/* 😀 */ export function value(): i32 { return false; }";
    let messages = [
        json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}),
        json!({"jsonrpc":"2.0","method":"initialized","params":{}}),
        json!({"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":main.as_str(),"version":1,"text":main_text}}}),
        json!({"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":helper.as_str(),"version":1,"text":invalid}}}),
        json!({"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":helper.as_str(),"version":2},"contentChanges":[{"text":"export function value(): i32 { return 42; }"}]}}),
        json!({"jsonrpc":"2.0","id":2,"method":"textDocument/formatting","params":{"textDocument":{"uri":main.as_str()},"options":{"tabSize":2,"insertSpaces":true}}}),
        json!({"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":helper.as_str()}}}),
        json!({"jsonrpc":"2.0","id":3,"method":"shutdown"}),
        json!({"jsonrpc":"2.0","method":"exit"}),
    ];
    let mut stdin = child.stdin.take().unwrap();
    stdin.write_all(b"Content-Length: 1\r\n\r\n{").unwrap();
    for message in messages {
        let bytes = serde_json::to_vec(&message).unwrap();
        write!(stdin, "Content-Length: {}\r\n\r\n", bytes.len()).unwrap();
        stdin.write_all(&bytes).unwrap();
    }
    drop(stdin);
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success(), "{output:?}");

    let mut cursor = Cursor::new(output.stdout);
    let mut replies = Vec::<Value>::new();
    loop {
        let mut header = String::new();
        if cursor.read_line(&mut header).unwrap() == 0 {
            break;
        }
        let length: usize = header
            .trim()
            .strip_prefix("Content-Length: ")
            .unwrap()
            .parse()
            .unwrap();
        let mut separator = [0; 2];
        cursor.read_exact(&mut separator).unwrap();
        assert_eq!(&separator, b"\r\n");
        let mut bytes = vec![0; length];
        cursor.read_exact(&mut bytes).unwrap();
        replies.push(serde_json::from_slice(&bytes).unwrap());
    }
    assert_eq!(
        replies[1]["result"]["capabilities"]["positionEncoding"],
        "utf-16"
    );
    assert_eq!(replies[0]["error"]["code"], -32700);
    let notifications = |uri: &url::Url| {
        replies
            .iter()
            .filter(|message| {
                message["method"] == "textDocument/publishDiagnostics"
                    && message["params"]["uri"] == uri.as_str()
            })
            .collect::<Vec<_>>()
    };
    let helper_messages = notifications(&helper);
    let helper_error = &helper_messages[0]["params"]["diagnostics"][0];
    assert!(
        helper_error["message"]
            .as_str()
            .unwrap()
            .contains("expected i32")
    );
    assert_eq!(
        helper_error["range"]["start"]["character"],
        invalid
            .split("false")
            .next()
            .unwrap()
            .encode_utf16()
            .count()
    );
    assert_eq!(helper_messages[1]["params"]["diagnostics"], json!([]));
    assert_eq!(helper_messages[2]["params"]["diagnostics"], json!([]));
    let main_messages = notifications(&main);
    assert!(
        main_messages[0]["params"]["diagnostics"][0]["message"]
            .as_str()
            .unwrap()
            .contains("cannot import")
    );
    assert_eq!(main_messages[2]["params"]["diagnostics"], json!([]));
    assert!(
        main_messages[3]["params"]["diagnostics"][0]["message"]
            .as_str()
            .unwrap()
            .contains("cannot import")
    );
    let formatting = replies.iter().find(|message| message["id"] == 2).unwrap();
    assert!(
        formatting["result"][0]["newText"]
            .as_str()
            .unwrap()
            .contains("\n  return value();\n")
    );
    assert!(!dir.path().join("main space.dm").exists());
    assert_eq!(
        replies.last().unwrap(),
        &json!({"jsonrpc":"2.0","id":3,"result":null})
    );
}
