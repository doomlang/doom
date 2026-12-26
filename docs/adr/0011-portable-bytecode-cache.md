# 0011 Cache bytecode from resolved project snapshots

The Rust bootstrap accepts an explicit cache directory for binary bytecode
emission. It resolves and parses imports on each invocation, then hashes the
loaded source bytes, module identities and order, resolved edges, cache schema,
and a build-time identifier covering compiler sources, dependencies, and target.
Bundled source is included in the snapshot. The key and lowering consume the
same snapshot so edits between invocations invalidate cached output without a
timestamp dependency.

Cache hits skip semantic analysis, register lowering, and encoding. Reads
check size, checksum, and portable bytecode validity. Writes use temporary
files and atomic publication so concurrent emitters can share a cache.
Unusable entries are misses. Use a trusted cache directory because the
checksum detects corruption and does not authenticate the producer.

This first cache operates at whole-project granularity. Native artifacts,
diagnostics, and self-hosted emission have their own paths. The implementation
retains old entries until the caller clears the cache directory.

## Per-source token reuse

Each source has a token entry keyed by its contents and compiler identity.
The records carry token kinds and byte offsets. Loading validates the record
structure and reconstructs source spans using the current snapshot's file ID.
An edit causes a miss for its source while unrelated files retain their token
entries. The project still reparses the token streams and resolves imports.
Token storage shares the bytecode cache's checksum and atomic write behavior.

## Initial measurement

A local Apple M5 run measured 12 invocations per mode using the release
bootstrap to emit `compiler/emit.dm` as bytecode. Each sample used a new
output file. The cold samples used distinct cache directories and each warm
sample reused its corresponding cold cache. Every artifact matched the
clean output. Median elapsed wall times, including startup and output
publication, were 5.15 ms clean, 6.19 ms cold, and 5.31 ms warm. This workload
showed no warm-cache speedup over a clean emit.
