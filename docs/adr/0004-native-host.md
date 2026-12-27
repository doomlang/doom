# Host native backend

Cranelift 0.125.4 generates host objects through the verified register IR.
Dependencies are locked and Apache-2.0 with the LLVM exception for the
Cranelift crates. The native feature is enabled by default. A build with
`--no-default-features` retains the CPU frontend and VM. The workspace requires
Rust 1.88 or later.

Initial host targets are macOS ARM64 (Mach-O) and Linux x86-64 (ELF). Object
emission uses the native baseline ISA and position-independent code. Use the
host C driver to link executables with its normal startup files. The linker
driver defaults to `cc`, with `CC` selecting an executable. Output is staged
in the destination directory and published without replacing existing files.

Map typed registers to Cranelift frontend variables, letting its SSA builder
place block parameters. Keep checked signed arithmetic and casts even with
`--release`. A native trap terminates through the host's trap mechanism.
Native execution uses the host stack. The VM's explicit fuel and frame
budgets remain VM-specific.

Use the target C calling convention for fixed signatures with i32, i64 and
void returns. The supported targets have a 32-bit C int, and the bootstrap
treats c_int as an i32 alias. C imports are declared with `extern "C" { ... }`.
A direct call to a C import or an unsafe DOOM function requires an unsafe
function body. Export C definitions with `export extern "C" function`. Exported
symbol names use the target's normal C decoration. Object output keeps
ordinary DOOM functions local. Only executable mode exposes an ordinary
DOOM main as the C entry point.

The VM and bytecode emitter reject units with C imports. Local definitions
with C linkage can still execute in the VM because their bodies are DOOM.
Interop relies on the foreign definitions matching their declared signatures.
Pointers, C bool, aggregates, variadics, dynamic loading, and unwinding across
C boundaries are outside this subset.

`doom emit --kind c-header` generates C prototypes from the checked export
signatures across the module graph. It uses the fixed-width types from
`stdint.h`. The round-trip C tests compile against the generated header.


The DOOM-written compiler emits native link IR for scalar C imports and
exports. The native driver verifies this artifact, builds objects and
executables, and can generate a C header from the recorded signatures.
See the [link IR ADR](0019-native-link-ir.md).
