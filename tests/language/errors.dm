// Errors that `?` puts into the error type of the function.
import { Json, JsonError } from "std/json";
import { readText } from "std/fs";
import { IoError } from "std/os";
import { run } from "std/async";

enum LoadError implements Display {
    Io(error: IoError),
    Syntax(error: JsonError),
    Missing(name: String),
}

function load(path: str): Result<Json, LoadError> {
    const text = readText(path)?;
    return Ok(Json.parse(&text)?);
}

function parse(text: str): Result<i64, LoadError> {
    const json = Json.parse(text)?;
    const count = json.get("count") ?? return Err(LoadError.Missing(`count`));
    return Ok(count.asInt() ?? 0);
}

async function later(text: str): Result<i64, LoadError> {
    return Ok(Json.parse(text)?.asInt() ?? 0);
}

test "an error goes into the variant that holds it" {
    assert(load("/no/such/file") is Err(Io(NotFound)));
    assert(parse("{") is Err(Syntax(_)) && parse("{}") is Err(Missing(_)));
    assert(parse("{\"count\": 3}").ok() == Some(3));
    assert(run(later("[")) is Err(Syntax(_)));
}

function count(text: str): Result<i64, LoadError> {
    const found = Json.parse(text).map((json) => json.asInt()).mapErr((error) => Missing(`${error.offset}`))?;
    return Ok(found ?? 0);
}

test "a closure makes the error that the function returns" {
    assert(count("7").ok() == Some(7));
    assert(count("[").err() is Some(Missing(place)) && place == "1");
}
