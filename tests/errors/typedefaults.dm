// Defaults for type parameters, and items of maps.
import { Map } from "std/map";
struct Two<T, N = u8> { a: T; b: N; }
struct Wrong<T extends Copy = String> { a: T; }
function f(a: Two): void {} //! 'Two' expects 1 to 2 type arguments, found 0
function g(a: Two<u8, u8, u8>): void {} //! 'Two' expects 1 to 2 type arguments, found 3
function h(a: Wrong): void {} //! String does not implement Copy
function main(): void {
    let map = Map<i64, i32>.new();
    map["a"] = 1; //! expected i64, found str
    map[1] = "a"; //! expected i32, found str
    const shared = &map;
    shared[1] = 2; //! cannot change
}
