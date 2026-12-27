# 0010 Define the first generic and SIMD subsets

## Explicit generic functions

A DOOM function may declare one type parameter using
`function identity<T>(value: T): T`. Calls provide a single explicit argument
using `identity<i32>(42)`. The parser recognizes a type argument after a
named callee when the next tokens are `<`, an identifier, `>`, and `(`.
Other occurrences of `<` retain their ordinary comparison grammar.

Each module resolves named generic declarations through its existing import
and export rules. The checker specializes an instance for each declaration
and concrete type, checks the body in its defining module, and queues any
additional instances discovered by calls. Caching signatures before body
checking supports recursive calls. A 1,024-instance project limit bounds
expansion. Instance metadata uses dense ranges of the shared syntax tree.

The first subset accepts `i32`, `i64`, `bool`, and copyable scalar-field
structs as type arguments. Specialized bodies are type-checked on use. The
subset excludes generic C signatures, generic entry points, inference, and
interface constraints.

The DOOM compiler also specializes this subset. It keeps template declarations
in its normal module symbol table and queues instances in the order they are
first needed during lowering. Each instance has a separate bytecode function
ID and a concrete signature registered before lowering its body. Templates are
checked on use. A type argument is resolved in the calling scope and the
specialized body sees the names of its defining module.

## Four-lane integer SIMD

`std/simd` provides `i32x4(a, b, c, d)`, `addWrap(a, b)`, `bitAnd(a, b)`,
`bitOr(a, b)`, `bitXor(a, b)`, and `lane(vector, index)`. Vectors are
copyable `i32x4` values. Addition wraps modulo 2³² per lane. Bitwise
operations act on the 32 bits of each lane. Extraction uses a zero-based
`i32` index and traps outside 0 through 3. Struct fields and the C ABI keep
their existing scalar restrictions.

The internal DOOM ABI flattens vectors into four contiguous `i32` registers.
DVM version 14 adds a typed vector operation with a scalar VM implementation.
The bytecode verifier requires four initialized scalar registers for each input
and space for four destination registers. Cranelift packs the lanes into
`I32X4` and uses its vector instructions. The LLVM bridge uses an unsigned
four-lane Clang vector to preserve wrapping semantics. The DOOM-written
compiler emits the same versioned opcodes.
