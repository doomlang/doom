// Variants without the name of their enum, where the type is known.
import { Box } from "std/box";

struct Circle { radius: f64; }
enum Shape { Circle(circle: Circle), Line(length: f64), Empty }
enum Color { Red, Green }
enum Tree { Leaf(value: i32), Fork(left: Box<Tree>, right: Box<Tree>) }

struct Options { color: Color = Green; shape: Shape = Empty; }
const START: Color = Red;

function size(shape: &Shape): f64 {
    return match (shape) { Circle(circle) => circle.radius * 2, Line(length) => *length, Empty => 0 };
}
function paint(color: Color, shape: Shape = Line(2)): f64 { return color == Red ? size(&shape) : 0; }
function pick(big: bool): Shape { return big ? Circle({ radius: 9 }) : Empty; }
function maybe(big: bool): Shape | null {
    if (big) { return Line(4); }
    return null;
}
function parse(text: str): Result<Color, Shape> {
    return match (text) { "red" => Ok(Red), "green" => Ok(Green), _ => Err(Empty) };
}
function sum(tree: &Tree): i32 {
    return match (tree) { Leaf(value) => *value, Fork(left, right) => sum(left) + sum(right) };
}

test "the expected type names the enum" {
    assert(paint(START) == 2 && paint(Red, Circle({ radius: 2 })) == 4 && paint(Green) == 0);
    assert(size(&pick(true)) == 18 && pick(false) is Empty);
    assert(maybe(true) is Some(Line(4)) && maybe(false) == null);
    assert(parse("red") is Ok(Red) && parse("green") is Ok(Green) && parse("blue") is Err(Empty));
    const options = Options { shape: Line(1) };
    assert(options.color == Green && options.shape is Line(_));
}

test "variants in lists and trees" {
    let shapes = Vector<Shape>.of([Empty, Line(1)]);
    shapes.push(Circle({ radius: 1 }));
    assert(shapes.iterate().map((shape) => size(shape)).sum() == 3);
    const tree: Tree = Fork(Box.new(Leaf(1)), Box.new(Fork(Box.new(Leaf(2)), Box.new(Leaf(3)))));
    assert(sum(&tree) == 6);
}

test "other names come first" {
    const Red = Color.Green;
    const color: Color = Red;
    assert(color == Color.Green);
}

function cut(text: str, out: &mut Vector<u8>): void { out.append(text.bytes()[..text.indexOf("b") ?? return]); }

test "a jump can end an index" {
    let out = Vector<u8>.new();
    cut("aab", &mut out);
    cut("aaa", &mut out);
    assert(out.length == 2);
}

enum Problem { Broken(reason: String), Range(from: i32, to: i32), Lost }
struct Forge { make: (f64) => Shape; }

function read(text: str): Result<i32, Problem> {
    return text.parseInteger<i32>().okOr(text.toString()).mapErr(Broken);
}

function between(make: (i32, i32) => Problem): Problem { return make(1, 2); }

test "variants are functions that build them" {
    assert(read("12").ok() == 12);
    match (read("x")) { Err(Broken(reason)) => assert(reason == "x"), _ => panic("not broken") }
    const lines = [1.0, 2.0].iterate().map((x) => *x).map(Shape.Line).collect();
    assert(lines.iterate().map(size).sum() == 3);
    assert(between(Range) is Range(1, 2));
    const make: (f64) => Shape = Line;
    assert(size(&make(4)) == 4);
    const forge = Forge { make: Shape.Line };
    assert(size(&(forge.make)(5)) == 5);
    const some = [1, 2].iterate().map((x) => *x).map(Some).collect();
    assert(some[1] == 2);
}

enum Piece implements Equal { Sign(char: u32), Word(text: String), Stop }

enum Trouble implements Equal { Missing(name: String), Empty }

function firstOf(list: &Vector<Piece>, name: str): Result<Piece | null, Trouble> {
    const first = list.first().okOr(Missing(name.toString()))?;
    return Ok(*first == Stop ? null : Some(Sign(1)));
}

function sizeOf(sizes: &Map<str, i32>, name: str): Result<i32, Trouble> { return sizes.get(name).cloned().okOr(Empty); }

function valueOf(value: i32 | null): Result<i32, Trouble> { return value.okOr(Empty); }

test "optional references compare with plain values" {
    const pieces = Vector.of([Piece.Sign('('), Word(`a`), Piece.Stop]);
    assert(pieces.first() == Sign('(') && pieces.first() != Stop);
    assert(pieces.get(1) == Some(Word(`a`)) && pieces.get(9) != Some(Stop));
    assert(pieces.get(2) == Some(&Piece.Stop) && pieces.get(2) == Piece.Stop);
    const none: Piece | null = null;
    const some: Piece | null = Stop;
    assert(pieces.get(9) == none && pieces.get(0) != none && pieces.get(2) == some && some != pieces.get(0));
    const numbers = [1 as u8, 2];
    assert(numbers.get(0) == 1 && numbers.get(1) != 1 && numbers.get(2) != 1 && numbers.get(0) == Some(1));
    const names = [`x`];
    assert(names.first() == "x" && names.first() == Some(`x`));
}

test "errors without the name of their enum" {
    assert(firstOf(&Vector.new(), "list") == Err(Missing(`list`)));
    assert(firstOf(&Vector.of([Piece.Stop]), "list") == Ok(null));
    assert(sizeOf(&Map.from([("a", 1)]), "a") == Ok(1) && sizeOf(&Map.new(), "a") == Err(Empty));
    assert(valueOf(null) == Err(Empty) && valueOf(3) == Ok(3));
}
