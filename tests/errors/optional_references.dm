// Optional references where a value is expected, and ways to read numbers.
enum Problem { Missing(name: String) }

function first(names: &Vector<String>): String | null { return names.first(); } //! expected String | null, found &String | null, copy the value with 'cloned()'
function size(sizes: &Map<str, i32>): Result<i32, Problem> { return sizes.get("a").okOr(Missing(`a`)); } //! expected Result<i32, Problem>, found Result<&i32, Problem>, copy the value with 'cloned()'
function number(text: str): f64 { return text.parse<f64>(); } //! str has no method 'parse', it has 'parseF64()', 'parseI64()', and 'parseInteger<T>()'

function main(): void { println(first(&Vector.new()) == null && size(&Map.new()).isOk() && number("1") > 0.0); }
