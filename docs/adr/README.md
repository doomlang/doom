# Design decisions

Why DOOM works the way it does. Each page describes one decision, the reasons
for it, and what it costs. Read them when you wonder "why not the other way?",
or before you propose a change to something they cover.

A decision that is replaced later moves to the [earlier decisions](history.md),
and the new record says what changed. To add one, copy the structure of a
recent record and take the next number.

- [0028 Write everything in DOOM and bootstrap from generated C](0028-compiler-in-doom-with-a-c-seed.md)
- [0029 Infer lifetimes and check borrows on instructions](0029-ownership-with-inferred-lifetimes.md)
- [0030 Check numbers in every build](0030-numbers-and-indexes.md)
- [0031 Separate functions that borrow from functions that own](0031-functions-that-own-captures.md)
- [0032 Resolve packages inside the compiler](0032-packages-in-doom.md)
- [0033 Interpret checked instructions at compile time](0033-compile-time-code.md)
- [0034 Turn async functions into state machines](0034-async-functions.md)
- [0035 Import headers with Clang](0035-c-interoperability.md)
- [0036 Build without an operating system](0036-freestanding-programs.md)
- [0037 Combine static and dynamic interfaces](0037-iterators-and-dynamic-interfaces.md)
- [0038 Build vectors into the type system](0038-simd-vectors.md)
- [0039 Split debug builds and cache objects](0039-parallel-builds-and-debugging.md)
- [0040 Reuse finished programs and keep C units stable](0040-reuse-of-finished-work.md)
- [0041 Run pieces of code inside the compiler and serve agents](0041-tools-for-agents.md)
- [0043 Compile with threads instead of a GPU](0043-threads-instead-of-a-gpu.md)
- [0044 Release builds of several files](0044-release-builds-of-several-files.md)
- [0046 Support Linux with glibc 2.35 or musl](0046-oldest-linux.md)
- [0047 Give every map a seed for its hashes](0047-hashes-with-a-seed.md)
- [0048 Borrow arguments of generic functions that take `&T`](0048-generic-functions-borrow.md)
- [0049 Let `?` turn errors into text](0049-errors-as-text.md)
- [0050 Wait with event queues in async programs](0050-event-queues-for-async.md)
- [0051 A registry with accounts at doompkg.org](0051-registry-with-accounts.md)
- [0052 Take encrypted connections from the system](0052-encryption-of-the-system.md)
- [0053 Keep HTTP/2 apart from sockets](0053-http2-without-sockets.md)
- [0054 Read the time zones of the system](0054-time-zones-of-the-system.md)
- [0055 Kernels are functions that also run on graphics cards](0055-kernels.md)
- [0056 The browser and builds prove who publishes](0056-publishing-access.md)
- [0057 Publish the standard library as a package](0057-standard-library-as-a-package.md)
- [0058 Operators for own types, and default values](0058-operators-and-default-values.md)
- [0059 Struct patterns, items of maps, and more defaults](0059-struct-patterns-and-items.md)
- [0060 Check captured variables like references, and `dyn` calls by implementation](0060-closures-in-the-borrow-checker.md)
- [0061 Patterns in conditions with `is`](0061-patterns-in-conditions.md)
- [0062 Patterns for lists](0062-list-patterns.md)
- [0063 WebSockets on the async server](0063-websockets-and-upgrades.md)
- [0064 Taking arrays apart](0064-array-patterns.md)
- [0065 Holders lend their value](0065-holders.md)
- [0066 Struct literals without a type](0066-open-struct-literals.md)
- [0067 Uses decide the type of a number](0067-types-of-numbers.md)
- [0068 Let `?` choose the variant of an error](0068-errors-in-enums.md)
- [0069 Variants without the name of their enum](0069-bare-variants.md)
- [0070 Formats of values in templates](0070-formats.md)
- [0071 Tests that expect a panic](0071-expected-panics.md)
- [0072 Closures and blocks that wait](0072-async-closures.md)
- [0073 Read references in `??` and branches](0073-reading-fallbacks.md)
