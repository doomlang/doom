import * as toml from "std/toml";
import { Json } from "std/json";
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
    assert(Json.parse("1e400").expect("valid").asNumber()! > 1e300, "overflow becomes infinity");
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
    match (toml.parse("a = 1\nb = ?")) {
        Ok(_) => panic("accepted"),
        Err(error) => assert(error.line == 2, "line"),
    }
}
