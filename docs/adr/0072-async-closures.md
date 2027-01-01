# 0072 Closures and blocks that wait

## Context

Only named functions could be async. A handler for `serve` or a small task for `spawn`
needed a function of its own, and every value it used had to be a parameter.

## Decision

- `async { ... }` is a future, and `async (x) => ...` is a closure that returns one. They
  become the same state machines as async functions.
- The future owns the parameters of its closure, because the call is over before it runs.
  It borrows other variables, like any closure.
- With `async move`, it owns everything. The future of one call can still run when the next
  call starts, so both need the values. Plain values are copied, and types with a `share`
  method such as `Arc` and `Rc` are shared. For anything else the compiler asks for an `Arc`.

In Rust, such a closure needs a block inside of it and a clone for each value, in front of
the block. The call of `share` happens without a word in the code, which we otherwise
avoid. It only raises a counter, and leaving it out could not mean anything else.

`async` stays a name that programs can use.

## Consequences

- An async closure cannot change the variables around it, because its calls can overlap. To
  keep a count, put it into an `Arc<Mutex<T>>` or an `Rc<Cell<T>>`. A block can change them.
- The compiler lowers the body twice, once to find out what it uses and returns.
