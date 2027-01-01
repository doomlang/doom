// Spellings of numbers and types that other languages have.
function count(items: []const u8): usize { return items.length; } //! a slice is only for reading without 'mut', write '[]T'
function read(value: &const i32): i32 { return *value; } //! a reference is only for reading without 'mut', write '&T'
