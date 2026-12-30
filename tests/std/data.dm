import { Json } from "std/json";
import { ArgumentParser } from "std/args";

test "json round trip" {
    const text = "{\"a\":[1,-2.5,true,null,\"x\\n\\\"\\u0001\"],\"b\":{},\"c\":[]}";
    const value = Json.parse(text).expect("valid");
    assert(`${value}` == text, `${value}`);
    assert(value.get("a")![1].asNumber()! == -2.5 && value.get("a")![0].asInt()! == 1, "access");
    assert(value.get("zz") == null && value.size() == 3, "missing");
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
