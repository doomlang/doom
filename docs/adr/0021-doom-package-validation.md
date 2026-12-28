# 0021 Validate package metadata in the DOOM compiler

`doomc validate-package MANIFEST LOCKFILE` parses both input files in DOOM.
It accepts the DOOM package metadata schema and Rust-generated version 1
lockfiles. The manifest reader supports escaped strings, multiline
values, dotted keys and dependency subtables. See the [package metadata
ADR](0024-expanded-package-metadata-and-cli.md) for the current subset.

The validator checks required fields, duplicate and unknown keys, exact
versions and comparator syntax, lock version, SHA-256 field encoding,
dependency indices, and graph reachability and acyclicity. It compares
the root package name, version, and alias set against the manifest. Each
input is bounded to 1 MiB. Failures report the file and a zero-based byte
offset and exit with status 3. Successful validation exits with status 0.

The validator computes the root manifest's SHA-256 digest and checks it
against the lockfile. Supply dependency manifests in lockfile order after
the two required arguments to check every manifest digest. In this mode,
the validator requires one manifest per lock record. It also checks that
the locked versions of direct dependencies satisfy the root manifest's
version requirements.

Version ordering and requirement matching live in `std/semver`. The
`doomc select-version` command chooses the highest matching version from
its supplied candidates, including the Rust resolver's deterministic
build-metadata tie-break. See the [lock generation ADR](0022-doom-lock-generation.md)
for directory discovery, lock generation, and release verification in DOOM.

`std/checksum` uses the existing Rust SHA-256 library in the VM and the
platform crypto library in native programs. macOS uses CommonCrypto and
Linux uses OpenSSL's libcrypto. DVM version 18 adds the checked digest
operation. Native Linux builds that use it require OpenSSL development
headers and link with libcrypto.
