# DOOM — Language and Compiler Specification v0.2

> Status: proposed engineering baseline, not a released language standard. Audience: human maintainers and local AI coding agents. DOOM is the selected project name; public branding clearance remains open. Examples describe intended syntax, not existing executable code.
>
> Notes about "the bootstrap" in this document refer to the first implementation in Rust, which [decision 0028](docs/adr/0028-compiler-in-doom-with-a-c-seed.md) replaced. [STATUS.md](STATUS.md) lists where the implementation differs from this document.

## 1. Mission and priorities

Build a native-first, general-purpose systems language with TypeScript/JavaScript-inspired syntax, C interoperability, predictable memory and runtime costs, fast compilation, portable bytecode, and early self-hosting. Target operating systems, embedded software, games, desktop applications, servers, CLI tools, numerical computing and eventually GPU programming. No language is optimal for every workload; resolve conflicts in favor of correctness, predictable semantics, native performance, compilation latency, then convenience. Do not claim C/Rust parity or GPU speedups until measured.

Inspiration: C (hardware and ABI), Rust (ownership), Zig (allocators and comptime), Go (simple compilation), TypeScript/JavaScript (syntax and local inference), Swift (readability), Odin (data-oriented design), Python (approachability), Julia (numerical concepts). Do not inherit JavaScript runtime semantics.

### Naming

Project name: **DOOM — Data-Oriented Optimizing Machine**. Source extension: `.dm` (two letters). CLI: `doom`; compiler executable: `doomc`; Rust bootstrap executable: `doom-bootstrap`; bytecode extension: `.dvm`; virtual machine: DOOM VM; package manifest: `doom.toml`; dependency lockfile: `doom.lock`; standard library: `std`; optional GPU compiler subsystem: DOOM Compute. Use `doom` as the user-facing driver and `doomc` as the compiler entry point; initially both may share the same implementation. The `.dm` extension is also used by Dream Maker, and DOOM is associated with the video game franchise and Doom Emacs. Trademark, repository and package-name availability have not been verified. Use original branding and review conflicts before public release.

## 2. Agent operating instructions

Use `.dm` consistently for source fixtures, examples, compiler sources and editor configuration. Do not confuse the language name with the game or implement game-specific features.

- Treat MUST as a requirement for the applicable milestone, SHOULD as a preferred design, and EXPERIMENTAL as research, not a dependency. Do not implement the entire roadmap at once.
- Inspect the repository before changing it. Preserve existing work. Record decisions in `docs/adr/` and maintain `STATUS.md` with completed tasks, test commands, blockers and next steps.
- Start with a Rust workspace, a minimal language subset and a CPU reference implementation. Prefer stable Rust, pinned dependencies, reproducible builds, small modules and explicit interfaces. Do not require GPU hardware or LLVM to run basic frontend tests.
- Every feature needs positive and negative tests, diagnostics and specification updates. Never silently accept unsupported syntax or substitute placeholder behavior. Do not claim tests passed unless executed. Keep changes small and reviewable.
- Avoid unsafe Rust unless justified and documented. Validate all untrusted source, bytecode, cached artifacts and GPU outputs. Use checked indexing and resource limits where appropriate.
- Ask the maintainer before changing public syntax, memory semantics, ABI, licensing or major dependencies. Proposed defaults below are sufficient to start the bootstrap subset; advanced semantics require ADRs.
- First deliverable: a CLI that lexes, parses, checks and executes a small integer program through bytecode, with useful source diagnostics. Then add native code generation and C ABI tests. Do not start with a GPU parser or full borrow checker.

## 3. Language principles

Static typing, local inference, explicit numeric conversions, no implicit type coercion, no unrestricted `any`, no dynamic object properties or prototype inheritance, no mandatory garbage collector, no mandatory VM or async runtime, no textual macros, no automatic semicolon insertion, no hidden heap allocation in core operations. Prefer composition, structs and interfaces over class inheritance. Support deterministic destruction, explicit allocators, safe references, unsafe raw pointers, native threads, SIMD and freestanding builds. Define evaluation order (proposed left to right). Make expensive operations visible. Zero-cost abstractions are a goal, not a blanket guarantee.

## 4. Syntax and grammar

Canonical syntax supersedes the earlier Rust-like `fn`, `var`, `->` proposals. Use `function`, `let`, `const`, `: ReturnType`, mandatory semicolons on statements and braces for control flow. UTF-8 source; initially ASCII identifiers, with Unicode identifiers deferred. `//` line comments and non-nesting `/* */` comments initially. Explicit delimiters; no type-dependent parsing or JavaScript regex literals. Fixed precedence and bounded lookahead where practical.

```typescript
import { println } from "std/io";
function main(): void {
    const name = "DOOM";
    let counter: i32 = 0;
    counter++;
    println(name);
}
function add(a: i32, b: i32): i32 { return a + b; }
const square = (x: i32): i32 => x * x;
comptime const PI: f64 = 3.141592653589793;
```

`const` prevents rebinding, `let` permits rebinding, `comptime const` requires compile-time evaluation. Mutability through references is governed separately by ownership rules. Arrow functions and closures are later features; capture modes and escaping allocation must be specified. Prefer stack storage when valid; escaping captures must not silently introduce unspecified allocation.

### Core grammar sketch (EBNF, not complete)

```ebnf
module       = { importDecl | functionDecl | structDecl | enumDecl | binding | externDecl } EOF ;
importDecl   = "import" "{" identifier { "," identifier } "}" "from" string ";" ;
functionDecl = [ "export" ] [ "unsafe" ] "function" identifier "(" [ params ] ")" ":" type block ;
params       = param { "," param } ;
param        = identifier ":" type ;
block        = "{" { statement } "}" ;
binding      = ( "let" | "const" ) identifier [ ":" type ] "=" expression ";" ;
statement    = binding | returnStmt | ifStmt | whileStmt | forStmt | expression ";" | block ;
returnStmt   = "return" [ expression ] ";" ;
ifStmt       = "if" "(" expression ")" block [ "else" ( block | ifStmt ) ] ;
whileStmt    = "while" "(" expression ")" block ;
```

The bootstrap resolves named imports from local relative file paths and imports explicitly exported functions. See [the local module ADR](docs/adr/0005-local-modules.md).

Use recursive descent for declarations/statements and Pratt parsing for expressions. Complete grammar incrementally. Proposed precedence, high to low: postfix calls/index/member, unary, multiplicative, additive, shifts, comparisons, equality, bitwise AND/XOR/OR, logical AND/OR, ternary, assignment. Define associativity; assignment right-associative, ordinary binary operators left-associative, logical operators short-circuit. Specify range and `as` precedence before implementation. Reject ambiguous constructs rather than consulting the type checker. Generic declarations use `<T extends Interface>`; generic calls prefer `f<T>(x)` if a deterministic syntactic rule works, otherwise use `f::<T>(x)` (alternative `f[T](x)` not preferred). Do not implement all three.

### Control flow

```typescript
if (temperature > 100) { println("Hot"); }
else if (temperature < 0) { println("Cold"); }
else { println("Normal"); }
for (let i = 0; i < 100; i++) { update(); }
for (const item of items) { println(item); }
for (const i of 0..100) { println(i); }
while (running) { update(); }
```

Support `break`, `continue`, `return`, ternary and eventually exhaustive `match`. Ranges `a..b` exclude b; `a..=b` includes b. Conditions must be bool, not truthy values. No implicit fallthrough. C-style loops and modern iteration both supported eventually.

## 5. Types and data model

| Category | Intended types |
|---|---|
| Signed integers | i8, i16, i32, i64, i128 |
| Unsigned integers | u8, u16, u32, u64, u128 |
| Floating point | f16, f32, f64 |
| Target-sized integers | usize, isize |
| Other primitives | bool, void |
| Text | str (borrowed UTF-8), String (owned) |
| Fixed arrays / slices | [T; N], []T |
| References | &T, &mut T |
| Raw pointers | *const T, *mut T |
| Optional / errors | T \| null, Option<T>, Result<T,E> |
| Other | tuples (T,U), simd<T,N>, structs, tagged enums, function types |

Bootstrap only needs i32, i64, bool, void initially. Proposed default integer literal type i32 when unconstrained, float f64; contextual literal typing and range checks. No implicit numeric widening. Explicit `as` conversions; specify narrowing and float-to-int semantics before implementing. Proposed checked integer arithmetic in all safe builds, explicit wrapping/saturating operations, division-by-zero trap; do not make debug/release change language semantics. Define shifts, signed division overflow, NaN, rounding, alignment, endianness and bounds checks in the numeric/memory ADR. Safe array/slice indexing checks bounds unless proven redundant. No global type inference or complex overload resolution.

### Structs, methods and interfaces

```typescript
struct Vector2 {
    x: f32;
    y: f32;
    function length(self: &Vector2): f32 {
        return sqrt(self.x * self.x + self.y * self.y);
    }
}
const position = Vector2 { x: 10.0, y: 20.0 };
interface Drawable { function draw(self: &Self): void; }
struct Circle implements Drawable {
    radius: f32;
    function draw(self: &Circle): void { /* implementation */ }
}
```

Value types by default; no object headers or implicit allocation. Explicit nominal interface implementation, static dispatch by default, explicit dynamic dispatch later (representation and lifetime ADR). Define receiver auto-borrow rules. Default struct layout may be compiler-selected; only explicit C representation guarantees C layout. No inheritance.

The M4 bootstrap supports nominal, copyable scalar-field structs and lexical
read-only i32 slices over immutable local arrays. Structs lower to scalar
registers through both backends. See [the bootstrap ownership
ADR](docs/adr/0006-bootstrap-ownership.md) for precise rules and pending cases.

### Generics, enums, narrowing

```typescript
function max<T extends Comparable>(a: T, b: T): T {
    return a > b ? a : b;
}
struct Pair<A, B> { first: A; second: B; }
const pair = Pair<i32, str> { first: 42, second: "Hello" };
enum Shape { Circle(radius: f32), Rectangle(width: f32, height: f32) }
function area(shape: Shape): f32 {
    return match (shape) {
        Circle(r) => PI * r * r,
        Rectangle(w, h) => w * h
    };
}
function findUser(id: u64): User | null { return null; }
```

Monomorphize generics with cached instantiations and recursion limits. Exhaustive pattern matching, explicit nullable values, flow narrowing only when mutation/aliasing cannot invalidate the proof. Ordinary safe references are non-null. Prefer nullable syntax as sugar for an optional tagged value; do not introduce unrestricted structural unions initially. Define enum layout, discriminants and niche optimizations separately.

### Errors

```typescript
function readConfig(): Result<Config, IOError> {
    const data = fs.read("config.json")?;
    return json.parse<Config>(data);
}
```

Use explicit Result and propagation `?` (error types must be compatible). No mandatory exceptions or unwinding. Candidate later sugar: `function readConfig(): Config throws IOError`. Choose Result first; do not implement two independent error systems. Define panic/trap and cleanup behavior, including FFI boundaries. Examples assume suitable error conversion or matching error types.

## 6. Memory, ownership and concurrency

Safe by default is a long-term guarantee that must be enforced, not merely advertised. Initial bootstrap may support a clearly marked unsafe subset before ownership checking is complete. Values with resources move by default; explicitly copyable primitives copy. One owner, deterministic destruction, shared immutable borrows or exclusive mutable borrow. Reject use-after-move, double free, dangling references, invalid aliasing and escaping stack references. Start with lexical lifetimes, then consider non-lexical lifetimes. Specify partial moves, reborrowing, destructors, interior mutability, lifetime annotations and thread transfer before claiming full safety.

```typescript
function printBuffer(buffer: &Buffer): void { println(buffer.length); }
function clearBuffer(buffer: &mut Buffer): void { buffer.clear(); }
function consumeBuffer(buffer: Buffer): void { }
function main(): void {
    let buffer = Buffer.allocate(1024);
    printBuffer(&buffer);
    clearBuffer(&mut buffer);
    consumeBuffer(buffer);
    // buffer is moved; further use is invalid.
}
```

Stack values, explicit heap allocation, arena allocation, optional reference counting and custom allocators. Allocator API must define alignment, failure, allocation size and ownership. Arena reset/destroy invalidates allocations; safe code must prove no live references survive. Avoid hidden allocation. Support explicit `defer` or RAII cleanup only after specifying ordering. Raw pointer dereference, pointer arithmetic and unchecked casts require unsafe context; unsafe does not disable unrelated type checks.

```typescript
unsafe function writeRegister(address: usize, value: u32): void {
    const pointer = address as *mut u32;
    // Use a volatile write intrinsic for actual MMIO.
    volatileWrite(pointer, value);
}
```

Define pointer provenance, alignment, initialization, aliasing, atomics, volatile access and data races before optimizing unsafe code. Native threads, synchronization, atomics and explicit shared ownership; data-race freedom in safe code is a goal. Async/await and selectable executors later; no mandatory event loop. Freestanding mode must permit custom entry points, no allocator, no OS, no mandatory runtime, explicit panic handler and target-specific hardware intrinsics.

The bootstrap provides owned file handles through `std/fs`. They move between
inferred const bindings in the same block and close on scope exit.
Recoverable file streams use the same ownership rules and expose bounded
chunk reads and writes with explicit status codes. See the [streaming
ADR](docs/adr/0026-recoverable-file-streams.md). The general reference and
destruction model remains open.

## 7. C interoperability and targets

```typescript
extern "C" {
    function malloc(size: usize): *mut void;
    function free(pointer: *mut void): void;
    function puts(text: *const u8): c_int;
}
export extern "C" function add(a: c_int, b: c_int): c_int {
    return a + b;
}
@repr("C")
struct NativeVector { x: f32; y: f32; z: f32; }
```

Foreign calls are unsafe unless wrapped by a verified safe API. C string literals `c"hello"` are NUL-terminated; define interior NUL handling. Target ABI determines `c_int`, `c_long`, pointer sizes, struct padding, calling conventions, aggregate returns and variadic promotions. Export unmangled symbols and generate headers (e.g. `int add(int a, int b);`). Support C function pointers, callbacks, unions, static/shared libraries and variadics incrementally. Never unwind across C boundaries. Validate layout and calls against a C compiler in both directions. Import headers eventually via Clang (`import c "stdio.h";`), not a new C parser; account for preprocessor flags, target and unsupported macros.

First target: host x86-64 Linux as proposed default; if development host differs, record target choice.
The bootstrap also emits macOS ARM64 objects and executables for the development host.
The initial C ABI subset covers fixed signatures with i32, c_int, i64 and void returns,
plus C header generation. See [the native ADR](docs/adr/0004-native-host.md). Later Windows x64, macOS ARM64/x64, Linux ARM64, embedded and wasm32. Object formats ELF, COFF, Mach-O and WASM as appropriate. Cross compilation must separate host and target layouts. Use system linker or LLD. No promise of universal C ABI support in MVP.

## 8. Compile-time execution and GPU language features

```typescript
comptime const TABLE = comptime {
    let values: [u32; 256];
    for (const i of 0..256) { values[i] = (i * i) as u32; }
    values
};
```

Illustrative future syntax; definite initialization must be checked. Reuse bytecode VM for compile-time functions, constants, reflection (`reflect.fields<T>()`), compile-time iteration and conditional compilation. Limit instructions, memory, recursion and generated code. Deterministic execution, no ambient filesystem/network/time/random access; explicit tracked build inputs only. Distinguish host execution from target layout. No unrestricted template metaprogramming or textual macros.

Future GPU programming is separate from GPU compiler acceleration. Candidate syntax:

```typescript
@gpu
kernel vectorAdd(a: []f32, b: []f32, out: []mut f32): void {
    const i = gpu.globalId();
    if (i < out.length) { out[i] = a[i] + b[i]; }
}
```

Illustrative only: slice mutability syntax, address spaces, dispatch, synchronization, bounds and GPU memory model remain open. Host dispatch via `gpu.defaultDevice()` and `device.dispatch(...)`. Potential targets SPIR-V, WGSL, PTX and Metal. Start with external WGSL kernels through wgpu; later write compiler kernels in DOOM. No GPU requirement for ordinary programs or compiler builds.

## 9. Compiler architecture

```mermaid
flowchart TD
 S[Source files] --> L[Lexer / token buffers]
 L --> P[Parser / flat syntax tree]
 P --> H[HIR / name resolution / type checking]
 H --> M[MIR / ownership / control flow]
 M --> I[Typed SSA / lowering / optimization]
 I --> B[Bytecode backend]
 I --> C[Cranelift fast native backend]
 I --> O[LLVM optimized backend]
 B --> V[VM / comptime / optional JIT]
 C --> E[Object / linker / executable]
 O --> E
```

Keep source spans, deterministic IDs, diagnostics and target information throughout. HIR resolves names/types; MIR expresses moves, drops, borrows and control flow; typed SSA supports backend lowering. Define IR invariants and verifiers (dominance, types, terminators, valid operands). Initially collapse unnecessary layers if documented; do not overbuild. Shared semantic lowering ensures all backends agree. Use differential tests across VM and native modes. Avoid optimizer transformations that assume undefined behavior not granted by the language.

### Backends and CLI

- Custom register-based bytecode VM: rapid execution, portable artifacts and comptime. Versioned format, explicit operand types, validated jumps/registers, call frames, bounded execution for untrusted/comptime workloads. Portable bytecode is not native machine code; JIT optional later. FFI via explicit target-compatible bridge, not arbitrary native calls in a sandbox.
- Cranelift: fast native debug builds and object emission; verify target and ABI support before committing. LLVM: optimized release builds, later LTO and vectorization. Neither backend guarantees performance parity. Native binaries must not require the VM.
- CLI: `doom check main.dm`, `doom run main.dm`, `doom build main.dm -o app`, `doom build main.dm --release`, `doom build main.dm --target wasm32`, `doom build main.dm --compiler-device auto` (future), `doom emit --kind bytecode|hir|mir|ssa`, `doom test`, `doom fmt`. Unsupported modes must report errors. Canonical future device selector: `--compiler-device auto|cpu|gpu`; default auto with CPU fallback. Provide deterministic diagnostics and nonzero exit codes on errors.

### Data-oriented frontend

Use contiguous buffers, arena allocation, integer IDs instead of pointer-heavy individually allocated trees, interned strings and compact source spans. Prefer SoA for bulk GPU operations; benchmark AoS versus SoA for CPU access. Example Rust representation:

```rust
struct SyntaxTree {
    kinds: Vec<u8>,
    left_children: Vec<u32>,
    right_children: Vec<u32>,
    source_starts: Vec<u32>,
    source_lengths: Vec<u32>,
}
```

Real trees require variable-length child ranges, sentinel rules and overflow handling. Define NodeId/TokenId/FileId newtypes, source byte offsets, child storage, invalid ID and maximum file sizes. Use immutable snapshots and per-worker arenas; deterministic merge/remap. Preserve trivia for formatter/IDE if needed. Avoid allocating one heap object per token. Keep serialization independent of host pointers and validate offsets.

## 10. Parallel and incremental compilation

Use Rayon initially for independent modules/functions, SIMD lexer where beneficial, content-addressed caching, lazy semantic queries, parallel codegen and a persistent compiler process later. Dependency graph at declaration granularity; distinguish interface changes from implementation changes and track generic instantiations, inlining, compile-time inputs and target flags. Handle cycles explicitly (SCCs or diagnostics). Cache keys include compiler/schema version, target, flags, source and dependencies. Atomic writes, corruption recovery and deterministic ordering. Avoid stale diagnostics and race-dependent output. Track peak RAM and avoid excessive task granularity. A change to a function body should not invalidate unrelated modules unless their generated code depends on it. Start with whole-file cache and evolve based on profiling.

## 11. GPU compiler research plan (EXPERIMENTAL)

GPU acceleration is optional, never a prerequisite for self-hosting. Build scalar CPU reference, then SIMD/multicore baseline, then GPU variants. GPU-friendly grammar: explicit braces and semicolons, fixed lexical rules, no textual preprocessor, independently parseable declarations, no semantic type information needed to parse. GPUs favor contiguous data, bulk scans and regular computation; divergent branches, small tasks and pointer-heavy graphs may lose to CPU.

| Stage | Qualitative suitability (unmeasured) |
|---|---|
| Character classification, delimiter scans, hashing | High |
| Lexing and token compaction | High potential, state handling required |
| Parsing independent declarations | Experimental / moderate |
| Constant folding, selected bulk IR passes | Workload-dependent |
| Dataflow, type and ownership checking | Difficult, irregular dependencies |
| Register allocation, machine code emission, linking | Low initial priority |

### GPU lexer experiment

1. Batch source files into buffers with explicit file boundaries. Classify bytes in parallel (letters, digits, whitespace, operators, quote/comment markers).
2. Compute chunk transition summaries for lexical states; compose via parallel prefix scan or equivalent. Handle escaped quotes, multiline comments, UTF-8, numeric literals, longest-match operators and tokens crossing chunk boundaries. Never interpret braces inside comments/strings as syntax.
3. Detect token starts/ends, prefix-sum counts, compact tokens, classify keywords and emit source spans. Handle malformed input deterministically.
4. Compare exact tokens and errors against CPU reference; fuzz chunk boundaries and malformed input. Measure upload, dispatch, scans, download, synchronization and total build latency.

### GPU parser experiment

Identify top-level declaration boundaries using token kinds and balanced delimiters; account for mismatches and recovery. Parse independent functions/declarations in parallel; first CPU tasks, then GPU workgroups or specialized parallel algorithms. A recursive-descent parser per GPU thread may diverge and exhaust stack; evaluate table-driven or segmented approaches. Allocate output via count/scan/write or bounded arenas; deterministic merge. Keep CPU fallback for malformed inputs, unsupported syntax and small workloads. Do not assume GPU parsing is inherently faster.

### Adaptive scheduling and performance model

Use wgpu/WGSL initially (portable compute); Vulkan Compute and CUDA are alternatives, not simultaneous requirements. Keep buffers resident across GPU stages where possible, batch dispatches, overlap CPU work, detect device capabilities, respect memory limits and fall back on device loss. Auto mode chooses CPU scalar/SIMD/multicore/GPU using measured crossover thresholds; expose forced modes for benchmarking. GPU must produce equivalent output, not merely approximate results.

Amdahl model: `T_new = T_cpu * (1-f) + T_cpu * f / s + overhead`, speedup `T_cpu/T_new`. Example 1000 ms, f=0.4, s=20, overhead=5 ms => 625 ms, 1.6x overall. For 10 ms, even a fast kernel may lose due to overhead. Measure end-to-end cold and warm runs, not kernel time alone. Integrated and discrete GPUs differ. Record hardware, driver, workload, compiler version, sample count and median/p95. Adopt GPU paths only when repeatable gains justify complexity.

## 12. Self-hosting strategy

Self-hosting is a primary milestone, not a final polish task. Rust stage 0 only needs the subset necessary to implement a compiler: primitives, control flow, structs/enums, arrays/slices, strings, collections, pointers/references, modules, file I/O, diagnostics, memory management and a working backend. Generics can be limited or temporarily replaced with specialized containers. Async, advanced reflection and GPU kernels are not blockers.

1. Stage 0: Rust bootstrap builds DOOM compiler sources.
2. Stage 1: DOOM-written compiler built by stage 0; initially port lexer/parser and then semantic analysis and codegen.
3. Stage 2: stage 1 builds the same compiler source.
4. Stage 3: stage 2 rebuilds it. Compare stage 2/3 binaries under reproducible settings, plus semantic test suites. Identical binaries are a consistency check, not proof of correctness or security.

```sh
cargo build --release
./target/release/doom-bootstrap build compiler/main.dm -o doomc-stage1
./doomc-stage1 build compiler/main.dm -o doomc-stage2
./doomc-stage2 build compiler/main.dm -o doomc-stage3
cmp doomc-stage2 doomc-stage3
```

Commands are target workflow, not currently available. Pin bootstrap versions and dependencies, normalize timestamps/paths, deterministic symbol order, archive stage 0 source and documented build instructions. Consider a minimal portable bootstrap path and independent verification later. Self-hosting means compiler source is DOOM; external LLVM, linker, GPU drivers and C ABI libraries may remain. Cranelift has a Rust API: plan a narrow C ABI bridge or replace it with an DOOM native backend; do not assume DOOM can call Rust APIs directly. Similarly use LLVM C API or bridge. Ordinary development should eventually not require rebuilding Rust code; full toolchain independence is a separate long-term goal.

The DOOM source port includes parsing, module and function resolution, scalar and
nominal typing, control-flow lowering, and bytecode generation for its own
compiler sources. The bootstrap test builds stage 1 with Rust, then verifies
byte-for-byte equality of the DOOM-built stages 2 and 3 and checks their output
on shared fixtures. The DOOM-written C11 backend translates the bootstrap
subset, including the compiler itself, for a host C toolchain. The resulting
native compiler reproduces its own C translation unit. See the [compiler port
instructions](compiler/README.md).

Future self-hosted GPU lexer kernels written in DOOM can classify bytes, scan and compact tokens. Keep a CPU reference and prebuilt or bootstrap-generated kernels to avoid circular dependencies. Compiler must build and run without GPU.

## 13. Repository and implementation technology

```text
doom/
  Cargo.toml
  bootstrap/rust/             # stage 0 workspace crates
    driver/ lexer/ parser/ syntax/ semantic/ hir/ mir/
    ownership/ optimizer/ incremental/
    backend-bytecode/ backend-cranelift/ backend-llvm/ gpu/
  compiler/                   # future self-hosted source
    main.dm
    frontend/ semantic/ ir/ backends/ gpu/ incremental/
  std/ runtime/
  tools/                      # CLI, formatter, package manager, LSP
  tests/                      # lexer, parser, compile-fail, runtime, ABI
  benchmarks/ examples/
  spec/                       # grammar, types, memory, ABI, compiler
  docs/adr/
  LANGUAGE_SPEC.md
  STATUS.md
```

This is the eventual layout; create only directories needed now. Rust stable, Rayon, wgpu, Cranelift, LLVM, Clang, LLD/system linker, custom bytecode VM, handwritten recursive descent/Pratt, custom typed IR, LSP. Verify dependency versions, licenses and target support before adoption. Keep LLVM/GPU behind optional features. Standard library: core (freestanding primitives, slices, traits), alloc (allocator-aware String/Vector/Map/arena), std (I/O, filesystem, networking, threading, time, process). Package manager later: `doom.toml` manifest, `doom.lock` lockfile, reproducible dependency resolution, target profiles and build graph. Formatter, language server, debugger/source maps and diagnostics are ecosystem priorities. No mandatory external runtime for freestanding targets.

## 14. Roadmap and acceptance gates

Estimates are rough solo-development planning, not deadlines. Production maturity likely takes years. Self-hosting is moved earlier than the original roadmap; GPU experiments may run independently.

| Milestone | Scope | Exit criteria |
|---|---|---|
| M0 specification (2–4 weeks) | core grammar, numeric semantics, CLI, ADRs | agreed MVP subset and fixtures |
| M1 frontend (1–2 months) | lexer, parser, spans, diagnostics, names/types | valid fixtures parse/check; invalid fixtures fail cleanly |
| M2 bytecode (1–2 months) | register VM, functions, arithmetic, branches | Fibonacci and recursive calls execute; verifier rejects invalid bytecode |
| M3 native/C ABI (1–2 months) | Cranelift, object/link, extern/export | standalone executable; C round-trip tests; VM/native parity |
| M4 systems/core library (2–4+ months) | structs, slices, allocators, ownership subset, file I/O | compiler-sized programs possible; safety tests for implemented subset |
| M5 initial self-hosting | port compiler, stage builds | stage 1 builds stage 2; stage 2 builds stage 3; test parity |
| M6 optimized native (1–3+ months) | LLVM, SSA passes, generics, SIMD | optimized benchmarks and semantic parity |
| M7 parallel/incremental (1–3+ months) | cache, dependency graph, SIMD, multicore | correct invalidation; measured latency improvements |
| M8 GPU research (2–6+ months) | GPU lexer/scans/parser experiments | CPU equivalence, measured crossover and fallback |
| M9 ecosystem (3–6+ months) | packages, LSP, formatter, debugger, libraries | documented workflows and integration tests |
| M10 long term | async, reflection, GPU kernels, wider targets | separate specifications and measurable gates |

### Initial program target

```typescript
function fibonacci(n: i64): i64 {
    if (n <= 1) { return n; }
    return fibonacci(n - 1) + fibonacci(n - 2);
}
function main(): i32 {
    return fibonacci(10) as i32;
}
```

The bootstrap implements this fixture in `examples/fibonacci.dm`.
See [STATUS.md](STATUS.md) for verified functionality and accepted inputs, and
[the integer ADR](docs/adr/0002-bootstrap-integers.md) for provisional details.

Expected process exit code 55 (VM result 55). Later add a loop from 0 to 20 and C `printf(c"%lld\n", ...)` with a target-correct `long long` argument and variadic promotions; or use std println. Do not block initial milestone on variadics or strings.

### First implementation sprint (execute in order)

- Create Cargo workspace with minimal driver/frontend/bytecode modules, README, STATUS and ADR directory. Record host target and dependency choices.
- Implement source manager and spans, token kinds, scalar lexer for keywords, identifiers, decimal integers, operators, comments and punctuation. Unit tests including malformed input, EOF and overflow.
- Implement flat AST and Pratt parser for integer expressions, function declarations, typed parameters, return, if/else, local bindings and calls. Recover diagnostics without infinite loops. Snapshot tests.
- Implement symbol resolution, function signatures, local scopes, primitive type checking, return-path validation and literal range checks. Reject unsupported features explicitly.
- Lower to minimal typed control-flow IR, verify it, emit register bytecode and implement VM with frames, recursion limit and arithmetic semantics. CLI check/run and bytecode dump.
- Add integration fixtures for arithmetic precedence, recursion, branches, invalid names/types, division by zero, malformed syntax. Run `cargo fmt --check`, `cargo clippy --workspace --all-targets`, `cargo test --workspace`. Document actual results.
- Only then add Cranelift native backend, linker integration and C ABI tests. Profile before optimizing.

## 15. Benchmarks and quality strategy

Aspirational targets, not measured: compiler startup <20 ms; CPU lexer >500 MB/s; small bytecode build <50 ms; small native build <100 ms; small incremental edit <20 ms; optimized runtime comparable to equivalent C; no mandatory freestanding runtime; GPU end-to-end improvement on sufficiently large workloads. Define hardware, source size, optimization, cache state and whether linking is included before treating these as acceptance thresholds.

Compare GCC/Clang, Rust, Zig, Go on equivalent workloads and optimization levels. Measure startup, cold/warm builds, incremental edits, lexer throughput, peak RAM/VRAM, executable size, runtime, GPU overhead. Use generated large modules and realistic compiler/library workloads. Include no-GPU baseline, integrated/discrete GPU where available. Record raw results and median/p95, avoid cherry-picking. Track regressions.

Testing: unit tests, golden diagnostics, compile-fail safety tests, property/fuzz tests for lexer/parser/IR/bytecode, VM/native differential tests, C ABI layout and bidirectional call tests, incremental versus clean build comparisons, CPU/GPU equivalence, deterministic bootstrap checks. Include malformed UTF-8, comments/strings, nesting, huge inputs, integer edge cases, invalid bytecode, cache corruption and device loss. CI CPU-only mandatory; GPU CI optional with explicit skipped status. No unverified claims of memory safety or production readiness.

## 16. Open decisions and explicit non-goals

Selected identity: DOOM and `.dm`. Proposed technical defaults: `function`, required semicolons, structs/interfaces, ownership/borrowing, Rust bootstrap, Result errors, wgpu research. Not yet ratified by maintainer. Resolve via ADRs: exact generic call syntax, receiver borrowing, closure captures, nullable representation, numeric conversion/overflow, enum layout, lifetime syntax, allocator API, panic/destructor behavior, concurrency memory model, module cycles, bytecode format, backend bridges, freestanding ABI, GPU slice/address-space syntax, licensing and branding. Do not let these block unrelated MVP work; document temporary subset semantics.

Non-goals for MVP: full TypeScript compatibility, JavaScript runtime, GC, class inheritance, arbitrary dynamic typing, implicit coercion, unrestricted metaprogramming, full borrow checker, GPU-only compiler, all platforms, complete C header translation, JIT, package registry, async runtime, self-written linker or LLVM replacement. These are either deliberately excluded or deferred as indicated above.

## 17. Definition of success

A small correct language first, then a useful systems language that can compile itself, then measurable improvements. The final vision is a readable TypeScript-inspired language with standalone native binaries, safe resource management, explicit low-level control, first-class C ABI, fast bytecode and native builds, reproducible self-hosting, and an adaptive CPU/SIMD/GPU compiler. Preserve simplicity and correctness while expanding capability.

**Agent: begin with M0/M1 and the first implementation sprint. Report the repository state, proposed first changes, assumptions and actual test results. Do not attempt all milestones in one change.**
