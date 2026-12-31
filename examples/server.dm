// A web server that keeps notes. Try:
//
//     curl http://127.0.0.1:8080/notes -d '{"title": "read the guide"}'
//     curl http://127.0.0.1:8080/notes?search=guide
//     curl http://127.0.0.1:8080/notes/0
import { AsyncListener, run } from "std/async";
import { Request, Response, serve } from "std/http";
import { FromJson, ToJson } from "std/json";
import { IoError } from "std/os";
import { Parameters, Router } from "std/web";

struct Note implements Clone, FromJson, ToJson {
    title: String;
    done: bool | null;
}

struct App {
    notes: Vector<Note>;
}

type Handler = (&mut App, &Request, &Parameters) => Response;

function list(app: &mut App, request: &Request, _: &Parameters): Response {
    const search = request.query("search") ?? String.new();
    return Response.json(200, app.notes.filter((note) => note.title.contains(&search)));
}

function add(app: &mut App, request: &Request, _: &Parameters): Response {
    const note = match (request.decode<Note>()) {
        Ok(note) => note,
        Err(error) => { return Response.text(400, &error); },
    };
    app.notes.push(note.clone());
    return Response.json(201, note);
}

function show(app: &mut App, _: &Request, parameters: &Parameters): Response {
    const index = parameters.get("index").parseU64();
    const note = index == null ? null : app.notes.get(index! as usize);
    return note == null ? Response.text(404, "there is no such note\n") : Response.json(200, note!);
}

function main(): Result<void, IoError> {
    let router = Router<Handler>.new();
    router.get("/notes", list);
    router.post("/notes", add);
    router.get("/notes/:index", show);

    let app = App { notes: Vector.new() };
    const listener = AsyncListener.bind("127.0.0.1", 8080)?;
    println("listening on http://127.0.0.1:8080");
    return run(serve(listener, move (request) => match (router.find(&request)) {
        Ok(route) => (*route.value)(&mut app, &request, &route.parameters),
        Err(response) => response,
    }));
}
