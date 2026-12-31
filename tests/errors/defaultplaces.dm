// Where parameters can have default values.
function first(a: i32 = 1, b: i32): i32 { return a + b; } //! parameter 'b' needs a default value too, because the one before it has one
interface Shape { function area(self: &Self, scale: i32 = 1): i32; } //! parameters of interfaces have no default values
