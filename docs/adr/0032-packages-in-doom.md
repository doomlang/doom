# 0032 Resolve packages inside the compiler

Supersedes 0015, 0018, and 0020 to 0026.

## Decision

`doom.toml` describes a package and `doom.lock` pins the version and SHA-256
checksum of each dependency from Git or a registry directory. A locked version
stays as long as the requirement accepts it. Otherwise the highest version in
the registry that satisfies the requirement is chosen. A package sees only the
dependencies it declares itself, and a package cannot depend on itself.

Two packages can require different versions of a third one. Both are then part
of the program, and their types are different types.

The registry is a directory, so any file sharing can host one. A hosted
registry needs decisions about identity and trust and is left open.
