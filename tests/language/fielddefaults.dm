// Default values of fields, `if` as a value, and leaving with `??`.
import { FromJson, Json } from "std/json";

const PORT: u16 = 8080;

function address(): String { return "localhost".toString(); }

struct Options implements Clone, FromJson {
    host: String = address();
    port: u16 = PORT;
    tags: Vector<String> = Vector.new();
    limit: u32 | null = 5;
    name: String;
}

struct Pair<A, B = A> {
    first: A;
    second: B | null = null;
}

struct Wrapper { options: Options = Options { name: "inner".toString() }; }

test "fills fields that a literal leaves out" {
    const plain = Options { name: "a".toString() };
    assert(plain.host == "localhost" && plain.port == 8080 && plain.tags.isEmpty() && plain.limit == Some(5));
    const other = Options { port: 1, limit: null, name: "b".toString() };
    assert(other.port == 1 && other.limit == null && other.clone().host == "localhost");
    const pair = Pair { first: 1 };
    assert(pair.first == 1 && pair.second == null);
    assert(Wrapper {}.options.name == "inner");
}

test "uses defaults for fields that are missing in json" {
    const read = Json.parse("{\"name\": \"x\", \"port\": 3}")!.decode<Options>()!;
    assert(read.name == "x" && read.port == 3 && read.host == "localhost" && read.limit == Some(5));
    assert(Json.parse("{\"name\": \"x\", \"limit\": null}")!.decode<Options>()!.limit == null);
    assert(Json.parse("{\"port\": 3}")!.decode<Options>().isErr());
    assert(Json.parse("{\"name\": \"x\", \"port\": \"y\"}")!.decode<Options>().isErr());
}

function sign(number: i32): str {
    return if (number < 0) { "minus" } else if (number == 0) { "zero" } else { "plus" };
}

test "gives values with an if" {
    assert(sign(-1) == "minus" && sign(0) == "zero" && sign(1) == "plus");
    const optional: i32 | null = 4;
    const text = if (optional != null) {
        const doubled = optional * 2;
        `${doubled}`
    } else {
        String.new()
    };
    assert(text == "8");
}

function first(text: str): Result<u64, String> {
    const number = text.parseU64() ?? return Err(`'${text}' is no number`);
    return Ok(number + 1);
}

function sum(texts: []str): u64 {
    let total: u64 = 0;
    outer: for (const text of texts) {
        for (const part of text.split(",")) {
            const owned = part.toString();
            if (owned == "end") { break outer; }
            total += owned.parseU64() ?? continue outer;
        }
        total += 100;
    }
    return total;
}

function quit(value: i32 | null): void {
    const known = value ?? return;
    assert(known == 1);
}

test "leaves a function or loop without a value" {
    assert(first("4")! == 5);
    match (first("x")) { Err(error) => assert(error == "'x' is no number"), Ok(_) => assert(false) }
    assert(sum(["1,2", "3,x,4", "5", "end", "6"]) == 211);
    quit(null);
    quit(1);
}
