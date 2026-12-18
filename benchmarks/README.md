# Native bootstrap benchmark

From the repository root, build a release Rust bootstrap and compare how
each native backend builds and runs the DOOM compiler.

```sh
cargo build --locked --workspace --release
python3 benchmarks/native.py --samples 5
```

The benchmark measures exit-to-exit wall time for building `compiler/emit.dm`
and then running each native executable to rebuild that source as portable
bytecode. It records compiler executable sizes, rotates backend order across
samples, and checks that every rebuild emits identical bytes.

A local run on Apple M5, macOS ARM64, and Apple Clang 21.0 used five samples
per backend. Times are medians, in milliseconds.

| Backend | Build stage 1 | Run stage 1 | Stage 1 bytes |
|---|---:|---:|---:|
| Cranelift debug | 102.3 | 201.0 | 104,080 |
| Cranelift release | 133.7 | 87.4 | 104,048 |
| LLVM release | 908.3 | 71.5 | 85,848 |

Emitted bytecode SHA-256
`4c5bea917132121326d0830ba059096fe533f8f1548ba16c5555dd44ccdef62f`.

On this compiler-rebuild workload, LLVM took longer to build stage 1 and
produced a smaller compiler that completed stage 2 faster than either
Cranelift mode. The measurements include process startup, linking where
applicable, and filesystem I/O. Broader performance comparisons need other
workloads and hosts.
