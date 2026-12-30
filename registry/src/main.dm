// A server for packages, see README.md.
import { details, home, missing } from "./pages.dm";
import { Problem, Store } from "./store.dm";
import { ARCHIVE_LIMIT } from "../../compiler/archive.dm";
import { ArgumentParser } from "std/args";
import * as executor from "std/async";
import { AsyncListener } from "std/async";
import { Fingerprint } from "std/hash";
import { Request, Response, serve } from "std/http";
import { printError } from "std/io";
import { Json } from "std/json";
import { Uri } from "std/uri";

export function answer(store: &Store, request: &Request): Response {
    const uri = Uri.parse(`http://registry${request.target}`);
    if (uri == null) { return refuse(&Problem.new(400, "the address is not valid")); }
    const parts = uri!.path.split("/").filter((part) => !part.isEmpty()).collect();
    const parameters = uri!.parameters();
    const query = parameters.iterate().filter((item) => item.0 == "q").map((item) => item.1.asStr()).next() ?? "";
    const isRead = request.method == "GET" || request.method == "HEAD";
    if (parts.length >= 2 && parts[0] == "api" && parts[1] == "v1") {
        const result = isRead ? read(store, request, parts[2..], query) : change(store, request, parts[2..]);
        return match (result) { Ok(response) => response, Err(problem) => refuse(&problem) };
    }
    if (!isRead) { return refuse(&Problem.new(405, "this address can only be read")); }
    if (parts.isEmpty()) { return html(200, &home(store, query)); }
    if (parts.length == 1 && parts[0] == "health") { return Response.text(200, "ok\n"); }
    if (parts.length == 2 && parts[0] == "packages") {
        const index = store.package(parts[1]);
        if (index != null) { return html(200, &details(&index!)); }
    }
    return html(404, &missing());
}

function html(status: u16, text: str): Response {
    let response = Response.text(status, text);
    response.headers.set("Content-Type", "text/html; charset=utf-8");
    response.headers.set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
    response.headers.set("X-Content-Type-Options", "nosniff");
    return response;
}

function json(status: u16, value: &Json): Response {
    let response = Response.text(status, `${value}`);
    response.headers.set("Content-Type", "application/json");
    return response;
}

function refuse(problem: &Problem): Response {
    let value = Json.object();
    value.set("error", Json.from(&problem.message));
    let response = json(problem.status, &value);
    if (problem.status == 401) { response.headers.set("WWW-Authenticate", "Bearer"); }
    return response;
}

function done(status: u16): Response {
    let value = Json.object();
    value.set("ok", Json.Bool(true));
    return json(status, &value);
}

function read(store: &Store, request: &Request, parts: []str, query: str): Result<Response, Problem> {
    const unknown = Problem.new(404, "there is nothing at this address");
    if (parts.isEmpty()) { return Err(unknown); }
    match (parts[0]) {
        "user" => {
            let value = Json.object();
            value.set("name", Json.Text(user(store, request)?));
            return Ok(json(200, &value));
        },
        "search" => {
            let list = Json.array();
            for (const item of store.search(query, 50).intoIterator()) { list.push(item); }
            let value = Json.object();
            value.set("packages", list);
            return Ok(json(200, &value));
        },
        "packages" => {},
        _ => { return Err(unknown); },
    }
    if (parts.length == 2) {
        const index = store.package(parts[1]).okOr(Problem.new(404, "there is no such package"))?;
        let response = json(200, &index);
        // Clients that know the current state do not need it again.
        let hash = Fingerprint.new();
        hash.update(&response.body);
        const tag = `"${hash.finish()[0].toBase(16)}"`;
        response.headers.set("ETag", &tag);
        response.headers.set("Cache-Control", "no-cache");
        if (request.headers.get("If-None-Match") == tag.asStr()) {
            response.status = 304;
            response.body.clear();
        }
        return Ok(response);
    }
    if (parts.length == 4 && parts[3] == "archive") {
        const bytes = store.archive(parts[1], parts[2]).okOr(Problem.new(404, "there is no such version"))?;
        let response = Response.new(200);
        response.body = bytes;
        response.headers.set("Content-Type", "application/gzip");
        response.headers.set("Cache-Control", "public, max-age=31536000, immutable");
        return Ok(response);
    }
    return Err(unknown);
}

function user(store: &Store, request: &Request): Result<String, Problem> {
    const header = request.headers.get("Authorization") ?? "";
    const token = header.stripPrefix("Bearer ") ?? "";
    return store.user(token).okOr(Problem.new(401, "a valid token is needed, see 'doom login'"));
}

function change(store: &Store, request: &Request, parts: []str): Result<Response, Problem> {
    const name = user(store, request)?;
    if (request.method == "PUT" && parts.length == 3 && parts[0] == "packages") {
        if (request.body.length > ARCHIVE_LIMIT) { return Err(Problem.new(413, "the package is too large")); }
        store.publish(&name, parts[1], parts[2], &request.body)?;
        println(`${name} published ${parts[1]} ${parts[2]}`);
        return Ok(done(201));
    }
    if (request.method == "POST" && parts.length == 4 && parts[0] == "packages" && (parts[3] == "yank" || parts[3] == "restore")) {
        store.setYanked(&name, parts[1], parts[2], parts[3] == "yank")?;
        return Ok(done(200));
    }
    if (parts.length == 4 && parts[0] == "packages" && parts[2] == "owners") {
        if (request.method != "PUT" && request.method != "DELETE") { return Err(Problem.new(405, "use PUT or DELETE")); }
        store.setOwner(&name, parts[1], parts[3], request.method == "PUT")?;
        return Ok(done(200));
    }
    return Err(Problem.new(404, "there is nothing at this address"));
}

async function run(store: Store, address: str, port: u16): Result<void, String> {
    const listener = AsyncListener.bind(address, port).mapErr((error) => `cannot listen on port ${port}: ${error}`)?;
    println(`listening on http://${address}:${listener.port().ok() ?? port}`);
    return (await serve(listener, move (request) => answer(&store, &request))).mapErr((error) => `the server stopped: ${error}`);
}

function main(): Result<void, String> {
    let parser = ArgumentParser.new("registry", "Keep packages and hand them out.");
    parser.positional("command", "serve, add-user, or remove-user");
    parser.rest("name", "name of the user");
    parser.option("data", "d", "directory for packages and users, 'data' by default");
    parser.option("address", "a", "address to listen on, 127.0.0.1 by default");
    parser.option("port", "p", "port to listen on, 7878 by default");
    parser.flag("help", "h", "show this help");
    const parsed = parser.parseProcess();
    if (parser.has("help")) {
        print(parser.usage());
        return Ok();
    }
    parsed?;
    const store = Store.open(parser.get("data") ?? "data")?;
    const names = parser.all("name");
    match (parser.get("command") ?? "") {
        "serve" => {
            const port = (parser.get("port") ?? "7878").parseU64();
            if (port == null || port! > 65535) { return Err(String.from("the port is not valid")); }
            return executor.run(run(store, parser.get("address") ?? "127.0.0.1", port! as u16));
        },
        "add-user" if (names.length == 1) => {
            println(store.addToken(&names[0])?);
            printError("Keep this token secret. It is not shown again.");
        },
        "remove-user" if (names.length == 1) => { store.removeUser(&names[0])?; },
        _ => { return Err(String.from("use 'serve', 'add-user NAME', or 'remove-user NAME'")); },
    }
    return Ok();
}
