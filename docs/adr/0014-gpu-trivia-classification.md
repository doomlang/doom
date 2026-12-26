# 0014 Classify lexical trivia with optional GPU compute

Use wgpu and a WGSL compute kernel behind the Rust bootstrap's `gpu` feature.
Each invocation classifies four packed source bytes and returns a byte flag
per source byte for ASCII whitespace, linefeeds, and block-comment ends.
Padding makes the next packed word available even at EOF. The CPU lexer
consumes flags in grammatical context, including skipping over markers
inside string literals. Device buffer limits and returned flag values are
checked before the results are used.

A forced GPU project check shares one device and pipeline across the loaded
modules. Each module currently uploads, dispatches, and reads back
individually. Auto mode defaults to CPU because the initial measurements
showed no crossover. Setting `DOOM_GPU_MIN_BYTES` opts into one calibration
on the first source at or above that size. The compiler returns the CPU
result for calibration. It selects the GPU for subsequent equal-sized or
larger sources only when the token stream or diagnostic agrees and the
GPU-assisted lex takes less than 80% of the CPU lex time. Initialization is
excluded from the timing comparison and is paid once per invocation. Smaller
sources use CPU, and no preference persists across invocations.

Device-loss and uncaptured-error callbacks record the failure. Readback polls
without blocking on a submission index and gives up after five seconds of
waiting for the mapping callback. Auto mode discards failed GPU work, re-lexes
the same source on CPU, and disables the GPU for the remaining modules. Forced
GPU mode reports the error. This bounds callback wait time in the compiler
and depends on the driver returning from individual API calls.

GPU tests are opt-in and require a hardware adapter. They check UTF-8
comments, packed word boundaries, malformed input, and bytecode equivalence
on the compiler project. The DOOM-written compiler remains CPU-based.

[wgpu 24 API and buffer mapping](https://docs.rs/wgpu/24.0.5/wgpu/struct.Buffer.html)
