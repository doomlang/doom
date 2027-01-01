import * as toml from "std/toml";
import { FromJson, Json, ToJson } from "std/json";
import { Map } from "std/map";
import { ArgumentParser } from "std/args";

test "json round trip" {
    const text = "{\"a\":[1,-2.5,true,null,\"x\\n\\\"\\u0001\"],\"b\":{},\"c\":[]}";
    const value = Json.parse(text).expect("valid");
    assert(`${value}` == text, `${value}`);
    assert(value.get("a")![1].asNumber()! == -2.5 && value.get("a")![0].asInt()! == 1, "access");
    assert(value.get("zz") == null && value.count() == 3, "missing");
    assert(Json.parse(&value.pretty(2)).expect("pretty") == value, "pretty text parses back");
    assert(Json.parse("{\"c\":[],\"b\":{},\"a\":[1,-2.5,true,null,\"x\\n\\\"\\u0001\"]}").expect("valid") == value, "order");
}

test "json construction" {
    let user = Json.object();
    user.set("name", Json.from("Ada"));
    user.set("big", Json.Int(9007199254740993));
    let list = Json.array();
    list.push(Json.Bool(false));
    user.set("list", list);
    assert(user.pretty(2) == "{\n  \"name\": \"Ada\",\n  \"big\": 9007199254740993,\n  \"list\": [\n    false\n  ]\n}", &user.pretty(2));
}

test "json text" {
    assert(Json.parse("\"\\ud83d\\ude00\\u00e9\\/\"").expect("valid").asText()! == "😀é/", "escapes");
}

test "json errors" {
    const cases = [
        "", "{", "[1,]", "[1 2]", "{\"a\"}", "{a:1}", "01", "1.", "-", "tru", "\"\\x\"", "\"\\ud800\"", "\"a", "1 2", "\"\n\"", "[1,",
    ];
    for (const text of cases) { assert(Json.parse(*text).isErr(), *text); }
    assert(Json.parse(&"[".repeat(100000)).isErr(), "depth is limited");
    match (Json.parse("[1, x]")) {
        Ok(_) => panic("accepted"),
        Err(error) => assert(`${error}` == "unexpected character at offset 4", &`${error}`),
    }
}

test "argument parsing" {
    let parser = ArgumentParser.new("copy", "Copy files.");
    parser.flag("force", "f", "overwrite files");
    parser.option("level", "l", "compression level");
    parser.positional("SOURCE", "file to read");
    parser.rest("TARGETS", "files to write");
    let items = Vector<String>.new();
    for (const item of ["-f", "--level=3", "a", "-l", "4", "b", "--", "-c"]) { items.push(String.from(*item)); }
    parser.parse(&items).expect("valid");
    assert(parser.has("force") && parser.get("level")! == "4" && parser.all("level").length == 2, "options");
    assert(parser.get("SOURCE")! == "a" && parser.all("TARGETS").length == 2 && parser.all("TARGETS")[1] == "-c", "positions");
    assert(parser.usage().contains("-l, --level VALUE  compression level"), &parser.usage());
    assert(parser.parse(&[String.from("--what")]).isErr(), "unknown");
}

test "toml" {
    const text = `# comment
title = "A\\tb" # end
numbers = [1, 0x1F, 1_000,
  -3, # inner
]
when = 2024-01-02T03:04:05Z
[server]
host.name = 'C:\\x'
port = 80
rate = 1.5e2
[server.tls]
on = true
[[item]]
id = 1
[item.sub]
x = 1
[[item]]
id = 2
[item.sub]
x = 2
inline = { a = 1, b.c = "d" }
long = """
one \\
   two"""
`;
    const root = toml.parse(&text).expect("valid");
    const expected = `{"title":"A\\tb","numbers":[1,31,1000,-3],"when":"2024-01-02T03:04:05Z",`
        .concat(`"server":{"host":{"name":"C:\\\\x"},"port":80,"rate":150.0,"tls":{"on":true}},`)
        .concat(`"item":[{"id":1,"sub":{"x":1}},{"id":2,"sub":{"x":2,"inline":{"a":1,"b":{"c":"d"}},"long":"one two"}}]}`);
    assert(`${root}` == expected, &`${root}`);
    const cases = [
        "a = 1\na = 2", "[a]\n[a]", "a", "a =", "a = 01", "a = 1 b = 2", "a = \"x", "[a", "a = [1", "a = 1__0", "= 1", "a = 1\n[a.b]",
    ];
    for (const bad of cases) { assert(toml.parse(*bad).isErr(), *bad); }
    const deep = "a.".repeat(100000);
    assert(toml.parse(&`${deep}a = 1`).isErr() && toml.parse(&`[${deep}a]`).isErr());
    match (toml.parse("a = 1\nb = ?")) {
        Ok(_) => panic("accepted"),
        Err(error) => assert(error.line == 2, "line"),
    }
}

enum Role implements Display, FromJson, ToJson { Admin, Guest(reason: String, days: u8) }

struct Address implements Display, FromJson, ToJson { street: String; number: u16 | null; }

struct User implements Display, FromJson, ToJson {
    name: String;
    age: u8;
    role: Role;
    tags: Vector<String>;
    address: Address | null;
    scores: Map<String, f64>;
}

struct Page<T> implements FromJson { items: Vector<T>; next: i32 | null; }

test "json becomes typed values" {
    const text = "{\"name\":\"Ada\",\"age\":36,\"role\":{\"Guest\":{\"reason\":\"new\",\"days\":3}},\"tags\":[\"a\"],\"address\":{\"street\":\"X\",\"number\":null},\"scores\":{\"m\":1.5}}";
    const user = Json.parse(text)!.decode<User>()!;
    assert(user.toJson().toString() == text && user.age == 36, `${user}`);
    const page = Json.parse("{\"items\":[{\"street\":\"A\",\"number\":7,\"more\":1}]}")!.decode<Page<Address>>()!;
    assert(page.items.length == 1 && page.items[0].number == Some(7 as u16) && page.next == null);
    const numbers = Json.parse("[0, 1e2, 18446744073709551615]")!;
    assert(numbers[1].decode<u64>() == Ok(100 as u64) && numbers.decode<Vector<f64>>()!.length == 3);
}

test "json that does not fit a type" {
    const cases: [](str, str) = [
        ("[]", "expected an object, found an array"),
        ("{\"name\":\"Ada\"}", "age: this field is missing"),
        ("{\"name\":\"Ada\",\"age\":300}", "age: expected a number from 0 to 255, found 300"),
        ("{\"name\":\"Ada\",\"age\":-1}", "age: expected a number from 0 to 255, found -1"),
        ("{\"name\":\"Ada\",\"age\":1.5}", "age: expected a whole number, found 1.5"),
        ("{\"name\":\"Ada\",\"age\":3,\"role\":\"Boss\"}", "role: unknown variant 'Boss'"),
        ("{\"name\":\"Ada\",\"age\":3,\"role\":\"Guest\"}", "role: expected an object, found \"Guest\""),
        ("{\"name\":\"Ada\",\"age\":3,\"role\":\"Admin\",\"tags\":[\"a\",4]}", "tags[1]: expected a text, found 4"),
        ("{\"name\":\"Ada\",\"age\":3,\"role\":\"Admin\",\"tags\":[],\"address\":{\"street\":1}}", "address.street: expected a text, found 1"),
    ];
    for (const (text, message) of cases) {
        const error = Json.parse(*text)!.decode<User>().err()!;
        assert(error == *message, &error);
    }
}

test "documents that start with a byte order mark" {
    assert(Json.parse("\u{FEFF}[1]").isOk() && Json.parse("[\u{FEFF}1]").isErr());
    assert(toml.parse("\u{FEFF}a = 1\r\n").expect("toml").get("a")!.asInt() == 1);
}

test "json numbers that no float can hold" {
    for (const text of ["1e400", "-1e400", "[1, 1e999]"] as [str; 3]) { assert(Json.parse(*text).isErr(), *text); }
    assert(Json.parse("1e308").expect("large").toString() == "1e+308" && Json.parse("1e-400").expect("small").asNumber() == 0.0);
}
