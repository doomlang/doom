# DOOM release candidate

This bundle contains the Rust `doom` driver and `doom-bootstrap`, the
DOOM-written `doomc` compiler, its portable bytecode in `libexec/`, and
the `std/`, `runtime/`, `examples/`, and `compiler/` source trees.
`BUILD-INFO.txt` records the source revision, target, and toolchain versions.
On Linux it also records the build host's glibc version and the highest
glibc symbol version imported by each executable. The Linux native
`doomc` uses OpenSSL's `libcrypto.so.3` for package checksums.

Use the bundle built for your host. Run the following commands from its
root directory.

```sh
./bin/doom --version
./bin/doom run examples/fibonacci.dm
```

Fibonacci exits with status 55. For native builds with `doom`, install a
host C toolchain. Optimized builds also require Clang.

```sh
./bin/doomc emit --kind c-source --std-dir std examples/sum_file.dm -o sum.c
cc -std=c11 -O2 -I runtime sum.c runtime/bytes.c -o sum
printf '30\n-5\n17\n' > numbers.txt
./sum numbers.txt
```

This example prints `42`. Programs using checksum intrinsics also need
`-DDOOM_SHA256` when linking the C runtime and `-lcrypto` on Linux.
`doomc` supports a subset of the driver commands. Use `doom` for the
VM, optimized native builds, the formatter, and the language server.
The toolchain and bytecode formats are still evolving.

The C interoperability example calls DOOM exports from C and calls back
into an imported C function. It uses both `i64` and `c_int`.

```sh
./bin/doomc emit --kind c-source examples/c_interop.dm -o c-interop.c
cc -std=c11 -O2 c-interop.c examples/c_interop.c -o c-interop
./c-interop
```
