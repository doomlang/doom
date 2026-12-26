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
individually. Auto mode selects CPU because the initial measurements showed
no crossover. Forced mode surfaces adapter and mapping failures. An adaptive
scheduler and retrying an interrupted GPU invocation on CPU remain open.

GPU tests are opt-in and require a hardware adapter. They check UTF-8
comments, packed word boundaries, malformed input, and bytecode equivalence
on the compiler project. The DOOM-written compiler remains CPU-based.

[wgpu 24 API and buffer mapping](https://docs.rs/wgpu/24.0.5/wgpu/struct.Buffer.html)
