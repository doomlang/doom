// Access to the structure of types. Everything is resolved at compile time.
export { typeName } from "./core/intrinsics.dm";

export extern "intrinsic" {
    // Call `visitor.field<F>(name: str, value: &F)` for every public field of
    // a struct, every element of a tuple, or the payload of the active variant
    // of an enum. The visitor's method is compiled for the type of each field.
    // An array is visited once as a slice without a name, and other types
    // have nothing to visit.
    function visitFields<T, V>(value: &T, visitor: &mut V): void;
    // Name of the active variant of an enum. Empty for other types.
    function variantName<T>(value: &T): str;
}
