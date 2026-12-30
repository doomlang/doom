// Requests to registries, with the encryption of the system or that of curl.
import { ARCHIVE_LIMIT } from "./archive.dm";
import { cacheDirectory } from "./package.dm";
import { VERSION } from "./options.dm";
import { createDirectories, removeTree, writeAtomic } from "std/fs";
import { Client, Request } from "std/http";
import { Json } from "std/json";
import { directory } from "std/path";
import { Command, id } from "std/process";
import { Duration } from "std/time";
import { Uri } from "std/uri";

type Step<T> = Result<T, String>;

export function isRemote(place: str): bool {
    return place.startsWith("http://") || place.startsWith("https://");
}

export function textAt(value: &Json, key: str): String {
    return ((value.get(key) ?? &Json.Null).asText() ?? "").toString();
}

export struct Reply {
    status: u16;
    body: Vector<u8>;

    function json(self: &Reply): Step<Json> {
        return self.status == 200 ? self.content() : Err(`the registry answers: ${self.problem()}`);
    }

    function content(self: &Reply): Step<Json> {
        const text = String.fromUtf8(&self.body) ?? String.new();
        return Json.parse(&text).mapErr((_) => String.from("the registry sent an invalid answer"));
    }

    // The explanation of the server.
    function problem(self: &Reply): String {
        const text = String.fromUtf8(&self.body) ?? String.new();
        const message = textAt(&(Json.parse(&text).ok() ?? Json.object()), "error");
        return message.isEmpty() ? `status ${self.status}` : message;
    }
}

function isLocal(url: str): bool {
    const uri = Uri.parse(url);
    if (uri == null) { return false; }
    const host = uri!.host ?? "";
    return host == "localhost" || host == "127.0.0.1" || host == "[::1]";
}

// Send a request. JSON and archives are told apart by their first byte.
export function ask(method: str, url: str, secret: str, body: []u8): Step<Reply> {
    if (!secret.isEmpty() && !url.startsWith("https://") && !isLocal(url)) { return Err(String.from("a token is only sent over https")); }
    let request = Request.new(method, requestTarget(url));
    if (!secret.isEmpty()) { request.headers.set("Authorization", `Bearer ${secret}`); }
    if (!body.isEmpty()) { request.headers.set("Content-Type", kindOf(body)); }
    request.body.append(body);
    let client = Client.new();
    client.headers.set("User-Agent", `doom/${VERSION}`);
    client.bodyLimit = ARCHIVE_LIMIT * 2;
    return match (client.send(url, request)) {
        Ok(response) => Ok(Reply { status: response.status, body: response.body }),
        Err(Unsupported) => askCurl(method, url, secret, body),
        Err(error) => Err(`cannot reach the registry: ${error}`),
    };
}

function kindOf(body: []u8): str { return body[0] == '{' ? "application/json" : "application/gzip"; }

function requestTarget(url: str): str {
    const start = (url.indexOf("://") ?? 0) + 3;
    const slash = url[start..].indexOf("/");
    return slash == null ? "/" : url[start + slash!..];
}

// For systems without std/tls. curl brings its own encryption. Its options
// come from standard input, where other users cannot see the token.
function askCurl(method: str, url: str, secret: str, body: []u8): Step<Reply> {
    const file = `${cacheDirectory()?}/upload-${id()}`;
    let settings = `url = "${url}"\nrequest = "${method}"\nuser-agent = "doom/${VERSION}"\nmax-filesize = ${ARCHIVE_LIMIT * 2}\n`;
    if (!secret.isEmpty()) { settings.push(`header = "Authorization: Bearer ${secret}"\n`); }
    if (!body.isEmpty() && body[0] == '{') {
        // It can contain secrets, too.
        const text = String.fromUtf8Lossy(body).replace("\\", "\\\\").replace("\"", "\\\"");
        settings.push(`data-raw = "${text}"\nheader = "Content-Type: ${kindOf(body)}"\n`);
    } else if (!body.isEmpty()) {
        createDirectories(directory(&file)).mapErr((error) => `cannot create '${file}': ${error}`)?;
        writeAtomic(&file, body).mapErr((error) => `cannot write '${file}': ${error}`)?;
        settings.push(`data-binary = "@${file.replace("\\", "/")}"\nheader = "Content-Type: ${kindOf(body)}"\n`);
    }
    let command = Command.new("curl");
    for (const item of ["--silent", "--show-error", "--proto", "=https", "--config", "-", "--write-out", "\n%{http_code}"]) { command.arg(*item); }
    const result = command.capture(settings.bytes(), Duration.fromSeconds(300));
    const _ = removeTree(&file);
    const done = result.mapErr((error) => `registries with https need curl on this system: ${error}`)?;
    if (done.status != 0) { return Err(`cannot reach the registry: ${String.fromUtf8Lossy(&done.stderr).trim()}`); }
    const line = done.stdout.length - done.stdout.iterate().reduce(0 as usize, (count, byte) => *byte == '\n' ? 0 : count + 1);
    const status = (String.fromUtf8(done.stdout[line..]) ?? String.new()).parseU64() ?? 0;
    return Ok(Reply { status: status as u16, body: Vector.from(done.stdout[..line - 1]) });
}
