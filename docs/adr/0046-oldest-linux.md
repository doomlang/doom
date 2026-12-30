# 0046 Support Linux with glibc 2.35 or musl

## Decision

Published Linux archives are built on Ubuntu 22.04 and need glibc 2.35 or
newer, which includes Debian 12, Ubuntu 22.04, and Fedora 36. Everyone else
builds the compiler from the checked-in C code with `tools/bootstrap.sh`,
which needs only a C compiler. That path is tested on Alpine, which uses musl.

Programs built with DOOM are not bound to this. They need the C library of the
system they are built on, or none when they are linked statically with musl:

```sh
doom build app.dm --release --target x86_64-linux-musl --cc "zig cc"
```

## Reasons

- Older systems have compilers that the project does not test. The generated
  code needs GNU C11 with statement expressions and `__int128`.
- A static compiler would run everywhere, but could not load OpenSSL, which
  `std/tls` finds while the program runs. Registries would need `curl` again.
