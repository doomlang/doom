# 0055 Kernels are functions that also run on graphics cards

This replaces [0045](0045-no-gpu-kernels-yet.md). The specification calls its
syntax illustrative and leaves dispatch, bounds, and the memory model open.

## Decision

```typescript
kernel scale(index: usize, out: []mut f32, from: []f32, factor: f32): void {
    out[index] = from[index] * factor;
}

scale.dispatch(from.length, &mut out, &from, 2.0);
```

- The first parameter is the index of the call. The others are numbers,
  structs of numbers, and slices of them. There is no `@gpu` and no device to
  choose.
- `dispatch` calls the kernel for every index below its first argument and
  returns when all calls are done. A direct call is an ordinary call.
- The compiler writes OpenCL C from the same instructions as for the processor.
  Checks of indexes, overflow, and casts stay. A failed one stops that call
  and leaves a number, and the program stops with the usual message.
- Kernels can call ordinary and generic functions, use structs, enums,
  references to local values, and constants. They cannot use the heap, text,
  closures, recursion, or global variables. The compiler says so at the place,
  also in `doom check`.
- Threads always start with the work. A graphics card takes over when the rest
  is expected to be faster there, including the 80 ms for building its program.
  Without OpenCL, threads do everything.

## Reasons

- 0045 feared that kernels could not stop the program. A shared number that
  the host reads afterwards is enough.
- It also feared a second backend. OpenCL C is close to the C that the
  compiler writes anyway, has 64-bit integers, `goto`, and pointers, and exists
  for the cards of Apple, NVIDIA, AMD, and Intel. Metal and WGSL lack `goto`,
  Vulkan needs a compiler for SPIR-V, and CUDA is limited to one maker.
- Nobody can guess from the count whether a card is faster. Adding two arrays of
  20 million numbers is faster with threads, and 4 million points of the
  Mandelbrot set are 13 times faster on the card.

## Consequences

- Results of `+`, `-`, `*`, `/`, and `sqrt` are the same on both sides if the
  card rounds correctly, except for numbers near zero that cards may flush to
  zero. Functions such as `sin` can differ in the last digits. `DOOM_GPU=off`
  and `DOOM_GPU=require` make the choice fixed.
- The compiler does not find two calls that change the same element. They need
  `Atomic<i32>` or `Atomic<u32>`. The types of parameters have no invalid
  values, so a mistake gives wrong numbers and nothing worse.
- Many cards cannot compute with `f64`. Threads run those kernels.
- Apple calls OpenCL deprecated. If it disappears, programs keep working with
  threads.
- Apple's compiler reads wrong bytes for some 64-bit indexes. The generated
  code uses 32 bits, and larger slices stay with threads. 3,600 random kernels
  then gave the same integers as the processor.
- There are no groups, barriers, images, or memory that stays on the card
  between two calls.
