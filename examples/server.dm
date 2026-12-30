// An HTTP server on one thread. Try `curl http://127.0.0.1:8080/hello/you`.
import { AsyncListener, run } from "std/async";
import { Request, Response, serve } from "std/http";
import { ToJson } from "std/json";
import { IoError } from "std/os";

struct Greeting implements ToJson {
    message: String;
    length: usize;
}

function handle(request: Request): Response {
    const name = request.target.stripPrefix("/hello/");
    if (name == null) { return Response.text(404, "try /hello/you\n"); }
    const greeting = Greeting { message: `Hello, ${name}!`, length: name.length };
    let response = Response.text(200, &`${greeting.toJson()}\n`);
    response.headers.set("Content-Type", "application/json");
    return response;
}

function main(): Result<void, IoError> {
    const listener = AsyncListener.bind("127.0.0.1", 8080)?;
    println("listening on http://127.0.0.1:8080");
    return run(serve(listener, move (request) => handle(request)));
}
