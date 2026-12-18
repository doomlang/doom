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
