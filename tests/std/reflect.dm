import { ToJson } from "std/json";
import { typeName, variantName, visitFields } from "std/reflect";

struct Address implements ToJson {
    street: String;
    number: u32;
}

enum Status implements ToJson {
    Active,
    Suspended(reason: String, days: i32),
}

struct User implements ToJson {
    name: str;
    admin: bool;
    score: f64;
    home: Address | null;
    tags: Vector<String>;
    status: Status;
    private secret: i32;
}

struct Describer {
    text: String;

    function field<T>(self: &mut Describer, name: str, _value: &T): void {
        self.text.push(`${name}: ${typeName<T>()}; `);
    }
}

function describe<T>(value: &T): String {
    let visitor = Describer { text: String.new() };
    visitFields(value, &mut visitor);
    return visitor.text;
}

function sample(): User {
    let tags = Vector<String>.new();
    tags.push(String.from("a"));
    const home = Address { street: String.from("Main"), number: 5 };
    const status = Status.Suspended(String.from("spam"), 3);
    return User { name: "Ada", admin: true, score: 1.5, home: home, tags: tags, status: status, secret: 1 };
}

test "visiting fields" {
    const user = sample();
    const text = describe(&user);
    assert(text.startsWith("name: str; admin: bool; score: f64; home: Address | null;"), &text);
    assert(!text.contains("secret"), "private fields stay hidden");
    assert(describe(&(1 as u8, "x")) == "0: u8; 1: str; ", "tuples");
    assert(describe(&user.status) == "reason: String; days: i32; ", "active variant");
    assert(variantName(&user.status) == "Suspended" && variantName(&Status.Active) == "Active", "variants");
}

test "json from values" {
    const text = `${sample().toJson()}`;
    const wanted = "{\"name\":\"Ada\",\"admin\":true,\"score\":1.5,\"home\":{\"street\":\"Main\",\"number\":5},\"tags\":[\"a\"],\"status\":{\"Suspended\":{\"reason\":\"spam\",\"days\":3}}}";
    assert(text == wanted, &text);
    assert(`${Status.Active.toJson()}` == "\"Active\"", "plain variants");
}
