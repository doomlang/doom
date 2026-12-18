# 0009 Optimize verified register code with block-local SSA

Release builds over both native backends run a shared optimization pass.
The pass models each scalar definition as an immutable value ID and tracks
which ID each register currently holds. Inputs from outside a region get
IDs on first use. Jump targets and opaque operations start new regions.
This makes dominance local to a straight-line instruction sequence.

Fold constants with the same checked operations as the VM. Leave an
arithmetic operation in place when evaluation would trap. Reuse an identical
unary or binary expression only if its earlier result still occupies a live
register and the operands have the same SSA IDs. The earlier evaluation must
already have completed on that path. Owners, calls, and control flow are
opaque to the optimizer.

The pass preserves the instruction count, branch targets, and source spans.
It verifies the input and rewritten register programs. Both native backends
continue consuming the same representation. LLVM applies its own SSA passes
after lowering. Cross-block propagation and explicit merge values are future
work.
