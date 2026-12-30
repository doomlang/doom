---
title: The standard library
description: Text, collections, files, network, HTTP, threads, async, JSON, regular expressions, encryption, and more, without dependencies.
path: /library
order: 8
---

# The standard library

It is written in DOOM, and a program only contains the parts it uses.

| | |
|---|---|
| **Text and numbers** | UTF-8 text, regular expressions that never take exponential time, big integers, mathematics, random numbers, SIMD |
| **Collections** | vectors, hash maps and sets that keep the order and resist chosen keys, sorted maps, bit sets, queues, heaps, arenas |
| **Files and programs** | files, directories, paths, child processes, arguments with generated help, requests to stop |
| **Network** | TCP, UDP, encrypted clients and servers, HTTP/1.1 and HTTP/2 clients and servers, WebSockets |
| **At the same time** | threads, parallel loops, locks, atomics, channels, async functions, kernels for graphics cards |
| **Formats** | JSON, TOML, CSV, tar, gzip, base64, hexadecimal, URLs, semantic versions, UUIDs |
| **Security** | SHA-1, SHA-256, SHA-512, HMAC, PBKDF2, HKDF, ChaCha20-Poly1305 |
| **Time** | dates, durations, time zones |
| **Development** | logging, reflection, readable output for any value, tests, benchmarks |

A web request, and JSON that becomes a typed value:

```typescript
import { Client } from "std/http";
import { FromJson, Json } from "std/json";

struct Project implements Display, FromJson { name: String; stars: u32; tags: Vector<String> | null; }

function main(): void {
    let client = Client.new();
    match (client.get("https://api.github.com/zen")) {
        Ok(response) => println(`${response.status}, ${response.body.length} bytes`),
        Err(error) => println(`no answer: ${error}`),
    }
    const text = "{\"name\": \"doom\", \"stars\": 3}";
    const project = Json.parse(text).expect("JSON").decode<Project>().expect("a project");
    println(project);
}
```

`doom docs std/http` shows a module on your machine, and the
[reference](../docs/std.md) has all of them.

A server with encryption, which answers in HTTP/2 or HTTP/1.1:

```typescript
import { AsyncListener, run } from "std/async";
import { Request, Response, serveAsync, ServerOptions } from "std/http";
import { IoError } from "std/os";
import { TlsServer } from "std/tls";

async function answer(request: Request): Response {
    return Response.text(200, `hello from ${request.path()}\n`);
}

function main(): Result<void, IoError> {
    let options = ServerOptions.new();
    options.tls = TlsServer.fromFiles("certificate.pem", "key.pem", ["h2", "http/1.1"])?;
    const listener = AsyncListener.bind("0.0.0.0", 8443)?;
    return run(serveAsync(listener, options, move (request) => answer(request)));
}
```
