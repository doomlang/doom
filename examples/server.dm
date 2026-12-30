// An HTTP server that keeps notes. Try:
//
//     curl http://127.0.0.1:8080/notes -d '{"title": "read the guide"}'
//     curl http://127.0.0.1:8080/notes?search=guide
import { AsyncListener, run } from "std/async";
import { Request, Response, serve } from "std/http";
import { FromJson, ToJson } from "std/json";
import { IoError } from "std/os";

struct Note implements Clone, FromJson, ToJson {
    title: String;
    done: bool | null;
}

function answer(notes: &mut Vector<Note>, request: &Request): Response {
    if (request.path() != "/notes") { return Response.text(404, "try /notes\n"); }
    if (request.method == "POST") {
        const note = match (request.decode<Note>()) {
            Ok(note) => note,
            Err(error) => { return Response.text(400, &error); },
        };
        notes.push(note.clone());
        return Response.json(201, note);
    }
    const search = request.query("search") ?? String.new();
    return Response.json(200, notes.filter((note) => note.title.contains(&search)));
}

function main(): Result<void, IoError> {
    const listener = AsyncListener.bind("127.0.0.1", 8080)?;
    println("listening on http://127.0.0.1:8080");
    let notes = Vector<Note>.new();
    return run(serve(listener, move (request) => answer(&mut notes, &request)));
}
