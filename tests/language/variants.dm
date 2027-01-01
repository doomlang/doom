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
