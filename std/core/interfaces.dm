import { String } from "../string.dm";

// Append readable text. Template literals and `println` use this.
export interface Display {
    function format(self: &Self, out: &mut String): void;
}

// Creates an independent copy. The compiler writes the methods of Clone,
// Display, Equal, Ordered, and Hashable for types that declare them without
// a body, by combining the fields.
export interface Clone {
    function clone(self: &Self): Self;
}

// Enables `==` and `!=` on structs and enums with payloads.
export interface Equal {
    function equals(self: &Self, other: &Self): bool;
}

// A negative result orders `self` first. Enables `<`, `<=`, `>`, and `>=`.
export interface Ordered {
    function compare(self: &Self, other: &Self): i32;
}

// Equal values must return equal hashes.
export interface Hashable {
    function hash(self: &Self): u64;
}

// Runs before the fields of a value are destroyed.
export interface Drop {
    function drop(self: &mut Self): void;
}

// `for (const item of iterator)` calls `next` until it returns null.
export interface Iterator<T> {
    function next(self: &mut Self): T | null;
}

// Other threads can use the value. The compiler derives this from the parts
// of a type. Types with raw pointers assert it with `unsafe extend`.
export interface ThreadSafe {}

// Satisfied by built-in types only.
export interface Integer {}
export interface Float {}
export interface Copy {}
