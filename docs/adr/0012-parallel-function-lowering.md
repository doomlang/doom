# 0012 Lower checked functions on scoped workers

Register lowering reads immutable checked project data and writes a separate
instruction stream per function. Use scoped CPU threads for contiguous
function chunks. Reassemble results in source-table order to preserve call
indices, entry points, and reproducible bytecode.

The worker count is bounded by the reported CPU parallelism, eight workers,
and the function count rounded up in groups of 32. Small projects lower
serially. If thread creation fails, lower the affected chunk on the calling
thread. Diagnostics continue to come from the serial checker before workers
start. Native code generation and bytecode serialization retain their
existing execution model.

The determinism test forces one and four workers on the same checked
program, compares serialized bytecode, and executes the result. The threshold
is provisional pending scaling measurements on larger workloads.
