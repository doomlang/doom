# 0013 Dispatch long comment searches to SIMD

Keep a single lexer state machine that selects scalar or accelerated
searches for comment terminators. The Rust lexer scans a short prefix in
scalar code and uses the pinned `memchr` dependency to search the remaining
bytes for a newline or the closing block-comment delimiter. The search
library dispatches to supported CPU instructions and supplies portable
fallbacks. The block scan overlaps the prefix by one byte so delimiters
crossing the boundary are found.

The `scalar-lexer` Cargo feature selects the reference searches throughout.
Differential tests compare token kinds, source spans, and diagnostics with
both implementations. DOOM adds no unsafe code for the optimization.

The DOOM-written tokenizer keeps its scalar implementation and reuses
lookahead bytes while skipping whitespace and comments. The parser port
tests cover adjacent comment delimiters, EOF, and division following comments.
The stage 2 and stage 3 bytecode comparison continues to verify self-hosting.

See the [benchmark](../../benchmarks/README.md#lexer-comment-scanning) for
synthetic and compiler-project workloads.
