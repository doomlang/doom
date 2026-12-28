# Native bootstrap benchmark

From the repository root, build a release Rust bootstrap and compare how
each native backend builds and runs the DOOM compiler.

```sh
cargo build --locked --workspace --release
python3 benchmarks/native.py --samples 5
```

The benchmark measures elapsed wall time for building `compiler/emit.dm`
and then running each native executable to rebuild that source as portable
bytecode. It records compiler executable sizes, rotates backend order across
samples, and checks that every rebuild emits identical bytes.

A local run on Apple M5, macOS ARM64, and Apple Clang 21.0 used five samples
per backend. Times are medians, in milliseconds.

| Backend | Build stage 1 | Run stage 1 | Stage 1 bytes |
|---|---:|---:|---:|
| Cranelift debug | 109.4 | 265.1 | 104,128 |
| Cranelift release | 143.3 | 86.8 | 104,096 |
| LLVM release | 960.3 | 79.5 | 85,912 |

Emitted bytecode SHA-256
`e439b3e038b28f6b08ec42527843fd6faf7531a88e1edab905e11979758f405b`.

On this compiler-rebuild workload, LLVM took longer to build stage 1 and
produced a smaller compiler that completed stage 2 faster than either
Cranelift mode. The measurements include process startup, linking where
applicable, and filesystem I/O. Broader performance comparisons need other
workloads and hosts.

## Lexer comment scanning

Run from the repository root with the workspace toolchain.

```sh
cargo run --locked --release --example lexer_bench --no-default-features
cargo run --locked --release --example lexer_bench --no-default-features --features scalar-lexer
```

The example warms up each workload and reports the median per-operation time
across 11 timed batches. The lexer workloads use preloaded source. The full
compiler workload includes source loading, parsing, semantic checks, register
lowering, and encoding, with the cache disabled.

A local Apple M5 run measured the following medians in microseconds.

| Workload | SIMD dispatch | Scalar |
|---|---:|---:|
| Synthetic source with 1,024 line and 1,024 block comments | 61.11 | 229.51 |
| Lex the DOOM parser source | 17.03 | 28.38 |
| Compile the DOOM compiler project to bytecode | 1,866.89 | 2,900.93 |

Six additional runs per mode with alternating order produced medians of
124.35 and 265.28 microseconds on the comment-heavy workload. Other local
activity caused substantial timing variation in that run. Earlier trials
also showed little change on the full compiler workload. Treat the results
as evidence for the comment-scanning fast path on this host. A stable
end-to-end speedup still needs controlled measurements.

## GPU trivia classification

Run on a machine with a supported hardware adapter.

```sh
cargo test --locked --release --no-default-features --features gpu \
    gpu_trivia_matches_cpu -- --ignored --nocapture
```

The test measures adapter and pipeline initialization separately. Classification
includes buffer allocation, input upload, command submission, synchronization,
and readback as one wall-clock interval. The GPU-assisted lexer additionally
consumes the returned flags on the CPU. Results below are warm medians of
11 operations from one Apple M5 run. Times are milliseconds.

| Source bytes | CPU lex | GPU classification with transfers | GPU-assisted lex |
|---:|---:|---:|---:|
| 4,088 | 0.002 | 1.303 | 1.304 |
| 65,534 | 0.025 | 1.339 | 1.357 |
| 524,286 | 0.193 | 1.525 | 1.694 |

Adapter and pipeline initialization took 10.388 ms in this run. A separate
single-sample check of the compiler's own project took 1.732 ms on CPU and
20.746 ms with an initialized GPU. Both produced identical bytecode.
No crossover was observed. Auto mode defaults to CPU. The opt-in scheduler
can calibrate on a local workload using `DOOM_GPU_MIN_BYTES`. These results
predate the bounded polling and device-loss recovery changes.

## Hello World

Run `cargo build --locked --workspace` and `python3 benchmarks/hello.py`.
The script bootstraps the DOOM-written compiler before timing, builds
equivalent programs that print one line, and verifies their output.
It records 15 builds after one warm-up and 200 launches per executable.
The build measurements include process overhead and write to fresh outputs.
Launch measurements include process creation, output capture, and exit.

Measured on macOS 27.3 ARM64 with DOOM 0.1.0 at `443f93d` and Rust 1.98.1.
Both native results are optimized and unstripped.

| Measurement | DOOM | Rust |
|---|---:|---:|
| Frontend to DVM, median | 4.26 ms | |
| DVM to native executable, median | 135.14 ms | |
| Complete native build, median | 139.29 ms | 123.45 ms |
| Native process launch through exit, median | 2.98 ms | 3.20 ms |
| Native executable size | 35,240 bytes | 469,176 bytes |
| Portable DVM artifact | 111 bytes | |

DOOM's total uses the median of paired frontend and LLVM-link times.
Rust uses `rustc -O`. This single-file benchmark does not measure large
projects, incremental work, compiler installation size, or isolated loader time.
