---
title: Questions and answers
description: The name, the license, production use, garbage collection, and more.
path: /faq
order: 11
---

# Questions and answers

**Does this have anything to do with the game?**
No. The name stands for Data-Oriented Optimizing Machine. The project is not
related to the video game DOOM, its makers, or Doom Emacs.

**Can I use it in production?**
We advise against it. The language can still change between versions, and
nobody independent has reviewed it.

**What does it cost?**
Nothing. The compiler, the library, and the registry are under the MIT license.

**Is there a garbage collector?**
No. Values are freed when their owner ends, which the compiler decides.

**Why does it generate C?**
It gives good optimization, debuggers, and almost every processor for free.
You never see the C code unless you ask for it with `--emit c`.

**Does the compiler use my GPU?**
No. We built a prototype and measured it. Opening the GPU takes longer than
reading and splitting 250,000 lines with all processor cores, so projects of
any usual size would compile more slowly.
[The measurements](../docs/adr/0043-threads-instead-of-a-gpu.md)

**Can I write GPU programs in DOOM?**
Only through a C library such as Vulkan. Kernels in DOOM need more design
work first.

**Which systems work?**
Linux and macOS are tested directly, Windows with Wine, and WebAssembly with
Node.js. The [status page](../STATUS.md) has the details.

**How can DOOM compile itself?**
The repository contains the compiler translated to C. A C compiler builds it,
the result compiles the DOOM source, and a comparison proves that it
reproduces itself.

**Does it send data anywhere?**
No. The compiler connects to a network only when you add or publish packages.

**How can I help?**
Try it, and report what is confusing. The
[contribution guide](../CONTRIBUTING.md) explains how to build and test.
