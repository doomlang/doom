// Struct literals that take their type from their place.
import { assertEqual } from "std/testing.dm";
import { Box } from "std/box.dm";

struct Point implements Equal, Display { x: i32; y: i32 = 0; }
struct Options implements Clone { retries: i32 = 3; name: String = "none".toString(); at: Point | null = null; }
struct Pair<T> { first: T; second: T; }

const ORIGIN: Point = { x: 0 };
const POINTS: []Point = &[{ x: 1 }, { x: 2, y: 3 }];

function make(x: i32): Point { return { x, y: 1 }; }
function maybe(x: i32): Point | null { return x > 0 ? { x } : null; }
function checked(x: i32): Result<Point, String> { return Ok({ x }); }
function use(options: Options = {}): String { return `${options.name} ${options.retries}`; }
function sum(point: &Point): i32 { return point.x + point.y; }
function swap<T>(pair: Pair<T>): Pair<T> { return { first: pair.second, second: pair.first }; }

test "the place decides the type" {
    assertEqual(make(5), { x: 5, y: 1 });
    assertEqual(maybe(2)!, { x: 2 });
    assertEqual(checked(3)!.x, 3);
    assertEqual(ORIGIN, { x: 0 });
    assertEqual(POINTS[1].y, 3);
    let point: Point = { x: 1 };
    point = { ...point, y: 9 };
    assertEqual(sum(&point), 10);
    assertEqual(sum(& { x: 4 }), 4);
    const list = Vector<Point>.of([{ x: 1 }, { x: 2 }]);
    assertEqual(list.length, 2 as usize);
}

test "options with defaults" {
    assertEqual(use().asStr(), "none 3");
    assertEqual(use({ retries: 5 }).asStr(), "none 5");
    assertEqual(use({ name: "a".toString(), at: { x: 1 } }).asStr(), "a 3");
    const options: Options = {};
    assertEqual(use({ ...options.clone(), retries: 1 }).asStr(), "none 1");
}

test "generic and nested literals" {
    const pair = swap<i32>({ first: 1, second: 2 });
    assertEqual(pair.first, 2);
    const nested: Pair<Point> = { first: { x: 1 }, second: { x: 2, y: 2 } };
    assertEqual(nested.second.y, 2);
    const boxed: Box<Point> = Box.new({ x: 7 });
    assertEqual(boxed.x, 7);
    const mapped = [1, 2].iterate().map((x): Point => ({ x: *x })).collect();
    const plain = [1, 2].iterate().map((x): Point => { x: *x, y: 1 }).collect();
    assertEqual(plain[1], { x: 2, y: 1 });
    const other = maybe(-1) ?? { x: 8 };
    assertEqual(other.x, 8);
    assertEqual(mapped[1].x, 2);
    const chosen: Point = match (mapped.length) { 2 => { x: 5 }, _ => { x: 6 } };
    assertEqual(chosen.x, 5);
}
