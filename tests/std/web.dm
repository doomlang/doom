import { createDirectories, removeTree, symbolicLink, writeText } from "std/fs";
import { Request, Response } from "std/http";
import { system, System } from "std/os";
import { environment, id } from "std/process";
import { assertEqual, assertText } from "std/testing";
import { Duration } from "std/time";
import {
    contentType, Cookie, escapeHtml, fileResponse, html, Parameters, readCookie, readForm, readMultipart, redirect, Router,
} from "std/web";

test "routes" {
    let router = Router<i32>.new();
    router.get("/a/:id", 1);
    router.get("/a/b", 2);
    router.post("/a/:other", 3);
    router.get("/files/*path", 4);
    router.get("/", 5);
    router.get("/a/:id/c", 6);
    const wanted = [
        ("/a/b", 2), ("/a/z%20z?q=1", 1), ("/a/b/c", 6), ("/files/x/y", 4), ("/files/", 4), ("/files", -404), ("/", 5),
        ("/q", -404), ("a", -404), ("/a/", -404), ("/a/b/", -404), ("/a/%zz", -400),
    ];
    for (const (path, value) of wanted) {
        const found = match (router.find(&Request.new("GET", *path))) { Ok(route) => *route.value, Err(response) => 0 - response.status as i32 };
        assertEqual(found, value);
    }
}

test "routes and methods" {
    let router = Router<i32>.new();
    router.get("/a/:id", 1);
    router.get("/a/b", 2);
    router.post("/a/:other", 3);
    // The fixed part has no POST, so the name takes it.
    const posted = router.find(&Request.new("POST", "/a/b")).ok()!;
    assertEqual(*posted.value, 3);
    assertText(posted.parameters.get("other"), "b");
    assertEqual(*router.find(&Request.new("HEAD", "/a/b")).ok()!.value, 2);
    const refused = router.find(&Request.new("PUT", "/a/b")).err()!;
    assertEqual(refused.status, 405);
    assertText(refused.headers.get("Allow")!, "GET, POST, HEAD, OPTIONS");
    assertEqual(router.find(&Request.new("OPTIONS", "/a/x")).err()!.status, 204);
}

type Handler = (&Request, &Parameters) => Response;

function show(request: &Request, parameters: &Parameters): Response {
    return Response.text(200, `${request.method} ${parameters.get("id")} ${parameters.get("rest")}`);
}

test "routes of functions" {
    let router = Router<Handler>.new();
    router.get("/users/:id/*rest", show);
    router.get("/", (_, _) => html(200, "<p>"));
    const answer = (request: &Request): Response => match (router.find(request)) {
        Ok(route) => (*route.value)(request, &route.parameters),
        Err(response) => response,
    };
    assertText(&answer(&Request.new("GET", "/users/a%2Fb/c/d")).asText()!, "GET a/b c/d");
    assertText(answer(&Request.new("GET", "/")).headers.get("Content-Type")!, "text/html; charset=utf-8");
}

test "html and redirects" {
    assertText(&escapeHtml("<a href=\"x\">Tom & 'Jerry' ü</a>"), "&lt;a href=&quot;x&quot;&gt;Tom &amp; &#39;Jerry&#39; ü&lt;/a&gt;");
    const response = redirect("/next");
    assertEqual(response.status, 303);
    assertText(response.headers.get("Location")!, "/next");
}

function posted(type: str, body: str): Request {
    let request = Request.new("POST", "/");
    request.headers.set("Content-Type", type);
    request.body = Vector.from(body.bytes());
    return request;
}

test "forms" {
    const fields = readForm(&posted("application/x-www-form-urlencoded; charset=utf-8", "a=1+2&b=%C3%BC&c"))!;
    assertEqual(fields.length, 3);
    assertText(&fields[0].1, "1 2");
    assertText(&fields[1].1, "ü");
    assert(readForm(&posted("text/plain", "a=1")) == null);
}

test "forms with files" {
    const body = "--X\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nhello\r\n--X\r\n"
        .concat("content-disposition: form-data; name=\"f\"; filename=\"a \\\"b\\\"; c.txt\"\r\nContent-Type: text/plain\r\n\r\nline\r\n--Y\r\n\r\n--X--\r\n");
    const parts = readMultipart(&posted("multipart/form-data; boundary=\"X\"", &body))!;
    assertEqual(parts.length, 2);
    assertText(&parts[0].name, "title");
    assert(parts[0].fileName == null);
    assertText(&String.fromUtf8(&parts[0].bytes)!, "hello");
    assertText(&parts[1].fileName!, "a \"b\"; c.txt");
    assertText(&parts[1].contentType!, "text/plain");
    assertText(&String.fromUtf8(&parts[1].bytes)!, "line\r\n--Y\r\n");
    // Every shortened body is damaged, and nothing crashes.
    for (const length of 0..body.length - 4) {
        assert(readMultipart(&posted("multipart/form-data; boundary=X", body[..length])) == null);
    }
    for (const type of ["multipart/form-data", "multipart/form-data; boundary", "multipart/form-data; boundary=", "multipart/form-data; boundary=\"X"]) {
        assert(readMultipart(&posted(*type, &body)) == null);
    }
}

test "cookies" {
    let request = Request.new("GET", "/");
    request.headers.add("Cookie", "a=1; session=x=y; b=");
    assertText(readCookie(&request, "session")!, "x=y");
    assertText(readCookie(&request, "b")!, "");
    assert(readCookie(&request, "c") == null);
    let cookie = Cookie.new("session", "abc");
    cookie.maxAge = Duration.fromSeconds(60);
    let response = Response.new(200);
    cookie.set(&mut response);
    assertText(response.headers.get("Set-Cookie")!, "session=abc; Path=/; Max-Age=60; Secure; HttpOnly; SameSite=Lax");
    let gone = Response.new(200);
    cookie.remove(&mut gone);
    assertText(gone.headers.get("Set-Cookie")!, "session=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax");
}

function fetch(root: str, path: str, headers: [](str, str)): Response {
    let request = Request.new("GET", "/");
    for (const (name, value) of headers) { request.headers.set(*name, *value); }
    return fileResponse(&request, root, path);
}

test "files for browsers" {
    const base = `${environment("TMPDIR") ?? environment("TEMP") ?? String.from("/tmp")}/doom-test-web-${id()}`;
    const root = &`${base}/public`;
    const _ = removeTree(&base);
    createDirectories(`${root}/sub`).expect("directories");
    writeText(`${root}/index.html`, "<p>home</p>").expect("file");
    writeText(`${root}/sub/data.json`, "0123456789").expect("file");
    writeText(`${root}/.secret`, "x").expect("file");
    writeText(`${base}/outside.txt`, "x").expect("file");
    writeText(`${base}/public-two.txt`, "x").expect("file");

    assertText(&fetch(root, "", []).asText()!, "<p>home</p>");
    const whole = fetch(root, "sub/data.json", []);
    assertText(whole.headers.get("Content-Type")!, "application/json");
    const tag = whole.headers.get("ETag")!;
    assertEqual(fetch(root, "sub/data.json", [("If-None-Match", tag)]).status, 304);
    assertEqual(fetch(root, "sub/data.json", [("If-None-Match", "\"other\"")]).status, 200);

    const ranges = [
        ("bytes=2-4", 206, "234"), ("bytes=7-", 206, "789"), ("bytes=-3", 206, "789"), ("bytes=-99", 206, "0123456789"),
        ("bytes=8-99", 206, "89"), ("bytes=10-", 416, ""), ("bytes=-0", 416, ""), ("bytes=4-2", 200, "0123456789"), ("bytes=0-1,3-4", 200, "0123456789"),
    ];
    for (const (range, status, text) of ranges) {
        const response = fetch(root, "sub/data.json", [("Range", *range)]);
        assertEqual(response.status as i32, status);
        assertText(&response.asText()!, *text);
    }
    assertText(fetch(root, "sub/data.json", [("Range", "bytes=2-4")]).headers.get("Content-Range")!, "bytes 2-4/10");
    assertEqual(fetch(root, "sub/data.json", [("Range", "bytes=2-4"), ("If-Range", "\"old\"")]).status, 200);

    const refused = [
        "../outside.txt", "..", "sub/../../outside.txt", ".secret", "/etc/passwd", "sub\\data.json", "C:/x", "sub//data.json", "missing", "sub",
        "nul", "con.txt", "index.html.", "index.html ", "index.html\0", "./index.html", "../public-two.txt", "sub/data.json/x",
    ];
    for (const path of refused) { assertEqual(fetch(root, *path, []).status, 404); }
    assertEqual(fileResponse(&Request.new("POST", "/"), root, "").status, 405);

    // Links must stay inside.
    if (system() != System.Windows && system() != System.Wasi) {
        symbolicLink("../outside.txt", `${root}/link.txt`).expect("link");
        symbolicLink("index.html", `${root}/good.html`).expect("link");
        assertEqual(fetch(root, "link.txt", []).status, 404);
        assertEqual(fetch(root, "good.html", []).status, 200);
    }
    removeTree(&base).expect("cleanup");
}

test "types of files" {
    assertText(contentType("a/b.HTML"), "text/html; charset=utf-8");
    assertText(contentType("a.tar.gz"), "application/gzip");
    assertText(contentType("a"), "application/octet-stream");
}
