# Local file modules

Use named imports with the existing module grammar. A path starts with
`./` or `../` and resolves relative to the importing file's canonical directory.
A path without an extension gets `.dm`. The loader accepts regular files
and deduplicates canonical paths, including shared transitive dependencies.
Imports allow plain, double-quoted paths without escape sequences. Package
paths such as `std/io` are deferred.

Only explicitly exported functions are visible to importers. Each module has
its own function namespace. Duplicate local or imported names are errors.
Imported names are local to the importing module. The root module alone
supplies the entry point. Identical C import declarations can share a symbol
across modules. Conflicting C declarations and multiple definitions of a C
symbol are diagnosed.

Resolve imports depth-first in source order. Reject a path that refers to an
active ancestor. This avoids module-cycle semantics while there are no global
initializers. Limit each project to 256 modules, 64 levels of import loading,
and 16 MiB of source. Each file retains its own source ID and span locations
in the shared syntax and register arenas. Bytecode carries file IDs and byte
offsets. Source-mode diagnostics use the corresponding file path and line.
