import { format } from "../../compiler/format.dm";
import { Sources } from "../../compiler/source.dm";

function formatted(text: str): String {
    let sources = Sources.new();
    return format(&mut sources, "test.dm", text) ?? String.from("failed");
}

function check(text: str, wanted: str): void {
    const once = formatted(text);
    if (once != wanted) { println(`\n${once}`); }
    assert(once == wanted, "unexpected layout");
    assert(formatted(&once) == once, "formatting twice changes the result");
}

test "spacing" {
    check("const a=1+2;", "const a = 1 + 2;\n");
    check("const a=b==c&&!d;", "const a = b == c && !d;\n");
    check("function f( a:&mut T ,b:[ ]u8 ):void{}", "function f(a: &mut T, b: []u8): void {}\n");
    check("import {a,b} from \"x\";", "import { a, b } from \"x\";\n");
    check("const a: &&T = &&b && !c;", "const a: &&T = &&b && !c;\n");
    check("import * as x from \"x\";", "import * as x from \"x\";\n");
    check("const a = -b * -c - d;", "const a = -b * -c - d;\n");
    check("const a: Vector<Box<T>> = c ? x : y;", "const a: Vector<Box<T>> = c ? x : y;\n");
    check("const a = `x ${ b+1 } y`;", "const a = `x ${ b+1 } y`;\n");
}

test "ambiguous signs keep their spacing" {
    check("const a = b ? -1 : *c;", "const a = b ? -1 : *c;\n");
    check("type A = []*const T;", "type A = []*const T;\n");
    check("for (const a of &b) {}", "for (const a of &b) {}\n");
}

test "indentation" {
    check("function f(): void {\nif (a) {\nb();\n}\n}", "function f(): void {\n    if (a) {\n        b();\n    }\n}\n");
    check("const a = b\n+ c;", "const a = b\n    + c;\n");
    check("f([\n1,\n2,\n]);", "f([\n    1,\n    2,\n]);\n");
    check(
        "function f(): void {\n  if (a\n && b) {\n c();\n }\n}",
        "function f(): void {\n    if (a\n        && b) {\n        c();\n    }\n}\n",
    );
}

test "attributes" {
    check("@repr(\"C\")\nstruct A {}", "@repr(\"C\")\nstruct A {}\n");
    check("@caller\nfunction f(): void {}", "@caller\nfunction f(): void {}\n");
    check(
        "extend A {\n@caller\nfunction f(): void {\na();\n}\n}",
        "extend A {\n    @caller\n    function f(): void {\n        a();\n    }\n}\n",
    );
    check("extend A {\n@caller export function f(): void {}\n}", "extend A {\n    @caller export function f(): void {}\n}\n");
}

test "comments and blank lines" {
    check("// a\n\n\n\nconst b = 1; // c  \n\n", "// a\n\nconst b = 1; // c\n");
    check("function f(): void {\n\n/* x */ a();\n\n}", "function f(): void {\n    /* x */ a();\n}\n");
    check("a();  // one\n      // two\nb();", "a();  // one\n      // two\nb();\n");
    check("", "");
}

test "invalid input is left alone" {
    assert(formatted("const a = \"x") == "failed", "syntax errors must be reported");
}

test "files from Windows" {
    check("a();  \r\n\r\n\r\n// b \r\nc();", "a();\r\n\r\n// b\r\nc();\r\n");
    check("a(`x\r\ny`);\r\nb();\r\n", "a(`x\r\ny`);\r\nb();\r\n");
    check("\u{FEFF}a();", "a();\n");
}
