# 0020 Share validated package plans with the DOOM compiler

The Rust driver continues to resolve TOML manifests, SemVer requirements,
lockfiles, and registry snapshots. After validating the lock, it can export
a transient host-specific package plan using \`doom pkg plan\`. The plan
records package roots, entry paths, scoped aliases, and registry file
allowlists. The DOOM compiler resolves individual imports against this
graph while loading source modules.

Plans start with \`DPM\\0\`, a u32 version of 1, and a u32 package count. The
root package is first. Each 32-byte package record contains a root string
range, entry string range, alias table offset and count, and registry file
table offset and count. Alias records contain a string range and a target
package ID. File records contain a string range. A zero file count means
the package uses editable local sources. All offsets are absolute byte
offsets and every integer is unsigned little-endian u32. String ranges
are offset and length pairs pointing to bytes without a terminator. Paths
use canonical absolute POSIX UTF-8 spellings.

The plan is an input to one compilation workflow, rather than a replacement
for \`doom.lock\`. Regenerate it before use to recheck manifests and registry
contents. Package versions and hashes are validated during export. The DOOM
compiler checks plan bounds, applies the longest enclosing package root
after canonicalizing source paths, and checks the registry file allowlist.
It reports unresolved aliases and forbids relative imports across package
boundaries. It does not rehash registry contents after plan export.


The DOOM compiler also exports plans with `doomc plan-package`. See
[locked plan generation in DOOM](0023-streaming-checksums-and-package-plans.md).
