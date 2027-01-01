## std/arena

Region allocation: values that all live until their arena is destroyed.

### Arena

```doom
export struct Arena {}
```

Allocation is a pointer increment, and it needs only a shared reference,
so earlier results stay usable. Values with destructors are rejected
because the arena does not run them.

- `function new(): Arena`
- `function create<T>(self: &Arena, value: T): &mut T`  
  Move a value into the arena.
- `function text(self: &Arena, value: str): str`  
  Copy text into the arena.
- `function copy<T extends Copy>(self: &Arena, items: []T): []T`  
  Copy the elements of a slice into the arena.
- `function capacity(self: &Arena): usize`  
  Bytes reserved from the system.
- `function reset(self: &mut Arena): void`  
  Forget every value and keep the largest block for reuse.
- `function drop(self: &mut Arena): void`

## std/args

Command-line parsing with generated help.

### ArgumentParser

```doom
export struct ArgumentParser {}
```

Describe the accepted arguments, then call `parse`.

- `function new(program: str, summary: str): ArgumentParser`
- `function flag(self: &mut ArgumentParser, name: str, short: str, help: str): void`  
  Accept `--name` without a value. The short form can be empty.
- `function option(self: &mut ArgumentParser, name: str, short: str, help: str): void`  
  Accept `--name VALUE` and `--name=VALUE`, any number of times.
- `function positional(self: &mut ArgumentParser, name: str, help: str): void`  
  Accept one argument by position.
- `function rest(self: &mut ArgumentParser, name: str, help: str): void`  
  Collect all remaining positional arguments.
- `function parseProcess(self: &mut ArgumentParser): Result<void, String>`  
  Parse the arguments of this process.
- `function parse(self: &mut ArgumentParser, items: []String): Result<void, String>`  
  `--` ends the options.
- `function all(self: &ArgumentParser, name: str): []String`  
  Every value given for a name.
- `function get(self: &ArgumentParser, name: str): str | null`  
  The last value given for a name.
- `function has(self: &ArgumentParser, name: str): bool`
- `function usage(self: &ArgumentParser): String`

### `extend Entry`


## std/ascii

Kinds of characters, for programs that read text byte by byte. Bytes above
127 belong to other alphabets and are of no kind here.

while (at < text.length && isDigit(text[at])) { at += 1; }

```doom
export function isDigit(byte: u8): bool
```

```doom
export function isHexDigit(byte: u8): bool
```

```doom
export function isLower(byte: u8): bool
```

```doom
export function isUpper(byte: u8): bool
```

```doom
export function isLetter(byte: u8): bool
```

```doom
export function isLetterOrDigit(byte: u8): bool
```

```doom
export function isSpace(byte: u8): bool
```

A space, a tab, or a character that ends a line or page.

```doom
export function isPunctuation(byte: u8): bool
```

Neither a letter, a digit, a space, nor a control character.

```doom
export function isControl(byte: u8): bool
```

```doom
export function toLower(byte: u8): u8
```

Other bytes stay as they are.

```doom
export function toUpper(byte: u8): u8
```

```doom
export function digitValue(byte: u8, base: u32 = 10): u32 | null
```

The value of a digit, also of those above 9 in a base of up to 36, such as 11
for 'b', or null.

## std/async

Runs async functions and combines futures. One thread runs all tasks of an
executor, and tasks give way to each other where they await something.

```doom
export function run<T>(future: Future<T>): T
```

Run a future to its end and return its result. Tasks from `spawn` run at
the same time, and those that are unfinished at the end are canceled.

### Spawned

```doom
export struct Spawned<T> {}
```

A task that runs next to others. It also runs to its end without this handle.

- `function join(self: Spawned<T>): Future<T>`  
  Wait for the result. Panics if the task was canceled.
- `function cancel(self: &Spawned<T>): void`  
  Stop the task where it waits, and destroy what it owns.
- `function isFinished(self: &Spawned<T>): bool`  
  Whether there is nothing left to do, because of the end or `cancel`.

```doom
export function spawn<T>(future: Future<T>): Future<Spawned<T>>
```

Start a task that runs next to the current one: `await spawn(work());`. The
handle gives its result later:

const task = await spawn(load());
const page = await task.join();

```doom
export function yieldNow(): Future<void>
```

Let other tasks run.

```doom
export function sleep(duration: Duration): Future<void>
```

```doom
export function both<A, B>(left: Future<A>, right: Future<B>): Future<(A, B)>
```

Run two futures at the same time.

```doom
export function all<T>(futures: Vector<Future<T>>): Future<Vector<T>>
```

Run futures at the same time and collect their results in order.

```doom
export function allDone(futures: Vector<Future<void>>): Future<void>
```

Run futures without a value at the same time until all of them are done.

```doom
export function race<T>(futures: Vector<Future<T>>): Future<T>
```

The result of the future that finishes first. The others are canceled.

```doom
export function timeout<T>(future: Future<T>, limit: Duration): Future<T | null>
```

Cancel a future that takes too long and return null.

### AsyncReader

Something that bytes come from while other tasks run.

- `function read(self: &mut Self, limit: usize, out: &mut Vector<u8>): Future<Result<usize, IoError>>`  
  Append up to `limit` bytes and return the count. Zero means the end.

### AsyncWriter

Something that takes bytes while other tasks run.

- `function write(self: &mut Self, bytes: []u8): Future<Result<void, IoError>>`  
  Write every byte.
- `function writeText(self: &mut Self, text: str): Future<Result<void, IoError>>`

### AsyncBufferedReader

```doom
export struct AsyncBufferedReader<R extends AsyncReader> {}
```

Reads lines or exact counts of bytes like `BufferedReader` of `std/io`:
`for await (const line of AsyncBufferedReader.new(stream)) { ... }`. Each line is
a `Result`.

- `function new(source: R): AsyncBufferedReader<R>`
- `function withLimit(source: R, limit: usize): AsyncBufferedReader<R>`  
  A longer line is an `InvalidData` error. Use this for senders that you do not
  trust, who could fill the memory with a line that never ends.
- `function inner(self: &mut AsyncBufferedReader<R>): &mut R`  
  What it reads from, for example to answer on the same connection. Bytes that
  are in the buffer are no longer there.
- `async function readLine(self: &mut AsyncBufferedReader<R>): Result<String | null, IoError>`  
  The next line without its ending, or null at the end. Nothing is lost when
  the future is canceled, for example by `timeout`.
- `async function readExactly(self: &mut AsyncBufferedReader<R>, count: usize): Result<Vector<u8> | null, IoError>`  
  Exactly `count` bytes, or null at the end. An end in the middle of them is an
  `InvalidData` error.

### `extend<R extends AsyncReader> AsyncBufferedReader<R> implements AsyncReader`

- `async function read(self: &mut AsyncBufferedReader<R>, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`

### `extend<R extends AsyncReader> AsyncBufferedReader<R> implements AsyncIterator<Result<String, IoError>>`

- `async function nextAsync(self: &mut AsyncBufferedReader<R>): Result<String, IoError> | null`

### Ticks

```doom
export struct Ticks implements AsyncIterator<Instant> {}
```

Gives the time at a steady pace, see `every`.

- `async function nextAsync(self: &mut Ticks): Instant | null`

```doom
export function every(pace: Duration): Ticks
```

Do something again and again: `for await (const _ of every(Duration.fromSeconds(1)))`.
The first time is after one duration. Slow work does not move the later times.

### AsyncListener

```doom
export struct AsyncListener implements AsyncIterator<Result<AsyncStream, IoError>> {}
```

A listener whose `accept` lets other tasks run. `for await` loops over the
connections, each of which is a `Result`.

- `function bind(host: str, port: u16): Result<AsyncListener, IoError>`
- `function from(listener: TcpListener): Result<AsyncListener, IoError>`
- `function share(self: &AsyncListener): AsyncListener`  
  Accept connections of the same address in another task or thread.
- `function port(self: &AsyncListener): Result<u16, IoError>`
- `async function accept(self: &AsyncListener): Result<AsyncStream, IoError>`
- `async function nextAsync(self: &mut AsyncListener): Result<AsyncStream, IoError> | null`
- `function ready(self: &AsyncListener): Future<void>`  
  Wait until somebody connects, unless another task is faster.

### AsyncStream

```doom
export struct AsyncStream implements AsyncReader, AsyncWriter {}
```

A connection whose reads and writes let other tasks run.

- `function from(stream: TcpStream): Result<AsyncStream, IoError>`
- `function connect(host: str, port: u16): Result<AsyncStream, IoError>`  
  Resolving the name and connecting blocks all tasks. Prefer
  `connectWithin`, which does not.
- `async function connectWithin(host: str, port: u16, limit: Duration): Result<AsyncStream, IoError>`  
  Connect within a time, which includes looking up the name. Other tasks
  run meanwhile.
- `async function read(self: &mut AsyncStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes. Zero means that the peer finished sending.
- `function handle(self: &AsyncStream): i64`  
  The socket, for libraries that use it themselves.
- `function ready(self: &AsyncStream, write: bool): Future<void>`  
  Wait until the socket has something to read, or room for writing.
- `function tryRead(self: &mut AsyncStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append what has already arrived, or fail with `WouldBlock`.
- `function tryWrite(self: &mut AsyncStream, bytes: []u8): Result<usize, IoError>`  
  Write what fits, or fail with `WouldBlock`.
- `async function write(self: &mut AsyncStream, bytes: []u8): Result<void, IoError>`  
  Write every byte.
- `function finish(self: &mut AsyncStream): Result<void, IoError>`  
  Tell the peer that no more data follows.
- `function split(self: AsyncStream): (ReadHalf, WriteHalf)`  
  Read in one task and write in another. The connection closes when both
  parts are gone.

### ReadHalf

```doom
export struct ReadHalf implements AsyncReader {}
```

The part of an `AsyncStream` that reads.

- `async function read(self: &mut ReadHalf, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`

### WriteHalf

```doom
export struct WriteHalf implements AsyncWriter {}
```

The part of an `AsyncStream` that writes. Without it, the peer learns that no
more data follows.

- `async function write(self: &mut WriteHalf, bytes: []u8): Result<void, IoError>`
- `function drop(self: &mut WriteHalf): void`

### Signal

```doom
export struct Signal {}
```

Lets tasks of one executor tell each other that something happened.

- `function new(): Signal`
- `function wait(self: &Signal): Future<void>`  
  Wait for the next notification.
- `function notifyOne(self: &Signal): void`  
  Continue the task that waits longest.
- `function notifyAll(self: &Signal): void`

```doom
export function inThread<R>(work: (move once () => R) & ThreadSafe): Future<Result<R, IoError>>
```

Do work that waits, such as reading a file, on a thread of its own while
other tasks run. It starts now, and still runs to its end when the future
is dropped. For a lot of short work, `Workers` start fewer threads.

### Workers

```doom
export struct Workers {}
```

Threads for work that would keep the other tasks of an executor waiting,
such as long calculations. They end after the value was destroyed.

- `function start(count: usize): Result<Workers, IoError>`
- `function share(self: &Workers): Workers`  
  Use the same threads from another thread.
- `function run<R>(self: &Workers, work: (move once () => R) & ThreadSafe): Future<R>`  
  Do work on one of the threads. It starts now, and still runs to its
  end when the future is dropped.

## std/base64

Base64 from RFC 4648, in the standard and the URL-safe alphabet.

```doom
export function encode(bytes: []u8): String
```

```doom
export function encodeUrl(bytes: []u8): String
```

Without padding, for use in URLs and file names.

```doom
export function decode(text: str): Vector<u8> | null
```

Decode either alphabet, with or without padding. Returns null for
malformed input, including nonzero unused bits.

## std/bench

Measure how long functions take, for programs in the `bench` directory of a
package, which `doom bench` runs.

function main(): void {
const text = "a,b,c".repeat(100);
bench("split", () => text.split(",").count());
}

### Measurement

```doom
export struct Measurement implements Display {
    median: Duration;
    fastest: Duration;
    calls: u64;
}
```

- `function format(self: &Measurement, out: &mut String): void`

```doom
export function keep<T>(value: &T): void
```

Use a value in a way that the optimizer cannot remove.

```doom
export function measure<T>(run: () => T): Measurement
```

Call a function for about half a second, and return the times. The function
returns something that depends on its work, or the optimizer could remove it.

```doom
export function bench<T>(name: str, run: () => T): void
```

Measure a function and print one line.

## std/bigint

Whole numbers of any size.

### BigInt

```doom
export struct BigInt implements Add, Clone, Display, Divide, Equal, Hashable, Multiply, Negate, Ordered, Remainder, Subtract {}
```

- `function from(value: i64): BigInt`
- `function fromU64(value: u64): BigInt`
- `function parse(text: str): BigInt | null`  
  Read decimal digits with an optional sign.
- `function fromBytes(bytes: []u8): BigInt`  
  Read the digits of a number without a sign, the highest byte first.
- `function toBytes(self: &BigInt): Vector<u8>`  
  The absolute value, the highest byte first, without leading zeros.
- `function toI64(self: &BigInt): i64 | null`  
  The value, unless it needs more bits.
- `function toU64(self: &BigInt): u64 | null`
- `function isZero(self: &BigInt): bool`
- `function isNegative(self: &BigInt): bool`
- `function isOdd(self: &BigInt): bool`
- `function bitLength(self: &BigInt): usize`  
  Number of bits of the absolute value.
- `function bit(self: &BigInt, index: usize): bool`  
  Whether a bit of the absolute value is set.
- `function negated(self: &BigInt): BigInt`
- `function abs(self: &BigInt): BigInt`
- `function add(self: &BigInt, other: &BigInt): BigInt`  
  What the operators do.
- `function subtract(self: &BigInt, other: &BigInt): BigInt`
- `function multiply(self: &BigInt, other: &BigInt): BigInt`
- `function divide(self: &BigInt, other: &BigInt): BigInt`
- `function remainder(self: &BigInt, other: &BigInt): BigInt`
- `function negate(self: &BigInt): BigInt`
- `function plus(self: &BigInt, other: &BigInt): BigInt`
- `function minus(self: &BigInt, other: &BigInt): BigInt`
- `function times(self: &BigInt, other: &BigInt): BigInt`
- `function divideBy(self: &BigInt, other: &BigInt): (BigInt, BigInt)`  
  The quotient, rounded towards zero, and the rest, which has the sign of
  this number. The divisor must not be zero.
- `function modulo(self: &BigInt, other: &BigInt): BigInt`  
  The rest that is not negative, for a positive divisor.
- `function pow(self: &BigInt, exponent: u32): BigInt`
- `function powModulo(self: &BigInt, exponent: &BigInt, modulus: &BigInt): BigInt`  
  This number to a power that is not negative, modulo a positive number.
  The time depends on the values, so do not use it with secret keys.
- `function gcd(self: &BigInt, other: &BigInt): BigInt`  
  The largest number that divides both.
- `function shiftLeft(self: &BigInt, count: usize): BigInt`  
  Multiply by a power of two.
- `function shiftRight(self: &BigInt, count: usize): BigInt`  
  Divide by a power of two, rounded towards zero.
- `function equals(self: &BigInt, other: &BigInt): bool`
- `function compare(self: &BigInt, other: &BigInt): i32`
- `function hash(self: &BigInt, seed: u64): u64`
- `function format(self: &BigInt, out: &mut String): void`

## std/binary

Fixed-width and variable-length integers in byte buffers.

### ByteWriter

```doom
export struct ByteWriter {
    bytes: Vector<u8>;
}
```

Appends values to a byte vector.

- `function new(): ByteWriter`
- `function littleEndian<T extends Integer>(self: &mut ByteWriter, value: T): void`
- `function bigEndian<T extends Integer>(self: &mut ByteWriter, value: T): void`
- `function varint(self: &mut ByteWriter, value: u64): void`  
  Seven bits per byte, lowest first (LEB128).
- `function signedVarint(self: &mut ByteWriter, value: i64): void`  
  Signed numbers alternate, so small magnitudes stay short.
- `function append(self: &mut ByteWriter, bytes: []u8): void`

### ByteReader

```doom
export struct ByteReader {
    readonly offset: usize;
}
```

Reads values from a byte slice. Every method returns null, without
advancing, when the input is too short or malformed.

- `function new(bytes: []u8): ByteReader`
- `function remaining(self: &ByteReader): usize`
- `function take(self: &mut ByteReader, count: usize): []u8 | null`
- `function littleEndian<T extends Integer>(self: &mut ByteReader): T | null`
- `function bigEndian<T extends Integer>(self: &mut ByteReader): T | null`
- `function varint(self: &mut ByteReader): u64 | null`
- `function signedVarint(self: &mut ByteReader): i64 | null`

## std/bitset

A set of small numbers that needs one bit for each.

### BitSet

```doom
export struct BitSet implements Clone, Equal {}
```

A set of small numbers that needs one bit for each.

- `function new(): BitSet`
- `function add(self: &mut BitSet, value: usize): bool`  
  Add a number. Returns whether it is new.
- `function remove(self: &mut BitSet, value: usize): bool`  
  Remove a number. Returns whether it was there.
- `function has(self: &BitSet, value: usize): bool`
- `function count(self: &BitSet): usize`  
  How many numbers are in the set.
- `function isEmpty(self: &BitSet): bool`
- `function clear(self: &mut BitSet): void`
- `function addAll(self: &mut BitSet, other: &BitSet): void`  
  Add all numbers of another set.
- `function keepAll(self: &mut BitSet, other: &BitSet): void`  
  Remove all numbers that are not in another set.
- `function removeAll(self: &mut BitSet, other: &BitSet): void`  
  Remove all numbers of another set.
- `function iterate(self: &BitSet): BitSetNumbers`  
  The numbers in increasing order.
- `function equals(self: &BitSet, other: &BitSet): bool`  
  Sets with the same numbers are equal, whatever their capacity.

### BitSetNumbers

```doom
export struct BitSetNumbers implements Iterator<usize> {}
```

- `function next(self: &mut BitSetNumbers): usize | null`

## std/box

Heap storage with single and shared ownership.

### Box

```doom
export struct Box<T> implements Clone, Holder<T> {}
```

Owns one value on the heap. Useful for recursive types.

- `function new(value: T): Box<T>`
- `function clone(self: &Box<T>): Box<T>`
- `function get(self: &Box<T>): &T`
- `function getMut(self: &mut Box<T>): &mut T`
- `function unwrap(self: Box<T>): T`  
  Move the value back out.
- `function drop(self: &mut Box<T>): void`

### `extend<T extends Display> Box<T> implements Display`

- `function format(self: &Box<T>, out: &mut String): void`

### `extend<T extends Equal> Box<T> implements Equal`

- `function equals(self: &Box<T>, other: &Box<T>): bool`

### `extend<T extends Ordered> Box<T> implements Ordered`

- `function compare(self: &Box<T>, other: &Box<T>): i32`

### `extend<T extends Hashable> Box<T> implements Hashable`

- `function hash(self: &Box<T>, seed: u64): u64`

### Rc

```doom
export struct Rc<T> implements Holder<T> {}
```

Shares a value between several owners on one thread. The last owner
destroys it. Cycles of owners are never destroyed, so break them with Weak.

- `function new(value: T): Rc<T>`
- `function share(self: &Rc<T>): Rc<T>`  
  Create another owner of the same value.
- `function get(self: &Rc<T>): &T`
- `function getMut(self: &mut Rc<T>): (&mut T) | null`  
  Exclusive access, or null while other owners or observers exist.
- `function owners(self: &Rc<T>): usize`
- `function isSame(self: &Rc<T>, other: &Rc<T>): bool`
- `function weak(self: &Rc<T>): Weak<T>`
- `function drop(self: &mut Rc<T>): void`

### `extend<T extends Display> Rc<T> implements Display`

- `function format(self: &Rc<T>, out: &mut String): void`

### `extend<T extends Equal> Rc<T> implements Equal`

- `function equals(self: &Rc<T>, other: &Rc<T>): bool`

### `extend<T extends Ordered> Rc<T> implements Ordered`

- `function compare(self: &Rc<T>, other: &Rc<T>): i32`

### `extend<T extends Hashable> Rc<T> implements Hashable`

- `function hash(self: &Rc<T>, seed: u64): u64`

### Weak

```doom
export struct Weak<T> {}
```

Refers to a shared value without keeping it alive.

- `function upgrade(self: &Weak<T>): Rc<T> | null`  
  Get an owner, or null when the value was destroyed.
- `function drop(self: &mut Weak<T>): void`

### Cell

```doom
export struct Cell<T> {}
```

Allows changes through a shared reference on one thread. Conflicting
access stops the program.

- `function new(value: T): Cell<T>`
- `function replace(self: &Cell<T>, value: T): T`  
  Store a value and return the old one.
- `function set(self: &Cell<T>, value: T): void`  
  Store a value and destroy the old one.
- `function update<R>(self: &Cell<T>, change: once (&mut T) => R): R`  
  Visit the value with exclusive access.
- `function drop(self: &mut Cell<T>): void`

### `extend<T extends Copy> Cell<T>`

- `function get(self: &Cell<T>): T`

### Owned

```doom
export struct Owned<D> implements Holder<D> {}
```

Owns a value of any type that implements an interface, such as
`Owned<dyn Shape>`. Collections can hold different types this way.

- `function from<T>(value: T): Owned<D>`  
  Move a value to the heap.
- `function new<T>(value: T): Owned<D>`  
  The same as `from`.
- `function get(self: &Owned<D>): &D`
- `function getMut(self: &mut Owned<D>): &mut D`
- `function drop(self: &mut Owned<D>): void`

## std/c

Strings for C libraries, which end with a zero byte.

### CString

```doom
export struct CString {}
```

Owned text that C functions can read.

- `function from(text: str): CString | null`  
  Returns null for text that contains a zero byte.
- `function pointer(self: &CString): *const u8`  
  Valid as long as this value.
- `function asStr(self: &CString): str`  
  The text without the final zero.

```doom
export unsafe function cBytes(text: *const u8): []u8
```

The bytes before the final zero. They must outlive the result.

```doom
export unsafe function fromC(text: *const u8): String | null
```

A copy of text that ends with a zero byte. Returns null for a null pointer
and for bytes that are not UTF-8.

## std/compress

Compression with DEFLATE from RFC 1951, and the gzip and zlib formats
around it.

### CompressError

```doom
export enum CompressError implements Display, Equal {
    Truncated,
    Invalid,
    Corrupt,
    TooLarge,
}
```

- `function format(self: &CompressError, out: &mut String): void`

```doom
export function inflate(bytes: []u8, limit: usize): Result<Vector<u8>, CompressError>
```

Restore what `deflate` compressed, up to `limit` bytes.

```doom
export function deflate(bytes: []u8): Vector<u8>
```

Compress bytes.

```doom
export function adler32(bytes: []u8): u32
```

```doom
export function gzip(bytes: []u8): Vector<u8>
```

Compress into the format of `.gz` files.

```doom
export function gunzip(bytes: []u8, limit: usize): Result<Vector<u8>, CompressError>
```

Restore a `.gz` file, up to `limit` bytes. Files that were joined are
restored one after the other.

```doom
export function zlib(bytes: []u8): Vector<u8>
```

Compress into the zlib format, which PNG files and HTTP use.

```doom
export function unzlib(bytes: []u8, limit: usize): Result<Vector<u8>, CompressError>
```

Restore data in the zlib format, up to `limit` bytes.

## std/core/future

The contract between async functions and the code that runs them.

### Wait

```doom
export struct Wait {
    handle: i64;
    read: bool;
    write: bool;
}
```

A socket that a future waits for.

### Task

```doom
export struct Task {}
```

Work that runs next to the future that started it.

- `function new(future: Future<void>): Task`  
  Tasks can outlive their creator, so they cannot borrow from it.
- `function poll(self: &mut Task, context: &mut FutureContext): bool`  
  Continue the work and return whether it is finished.
- `function drop(self: &mut Task): void`

### Waker

```doom
export struct Waker {}
```

Lets a task continue that waits for something other than a socket or the
time. Any thread can use it.

- `function wake(self: &Waker): void`  
  The task is polled again. It may already be finished, which is no error.
- `function isSame(self: &Waker, other: &Waker): bool`  
  Whether both wake the same task.
- `function drop(self: &mut Waker): void`

### AsyncIterator

Gives items that take a while to arrive. `for await` loops over them, and the
result is null after the last one.

- `function nextAsync(self: &mut Self): Future<T | null>`

### FutureContext

```doom
export struct FutureContext {
    waits: Vector<Wait>;
    deadline: i64;
    spawned: Vector<Task>;
    events: *mut void;
    task: u64;
    awaitsWaker: bool;
}
```

Collects what the polled futures wait for.

- `function new(): FutureContext`  
  Without an executor, wakers have no effect.
- `function wakeAt(self: &mut FutureContext, nanoseconds: i64): void`  
  Poll again at a time on the monotonic clock. Zero polls at once.
- `function wakeOn(self: &mut FutureContext, handle: i64, read: bool, write: bool): void`  
  Poll again when a socket can be read or written.
- `function waker(self: &mut FutureContext): Waker`  
  Poll again when somebody calls `wake` on the result.

### Future

```doom
export struct Future<T> {}
```

A computation that makes progress only while it is polled. Calling an
`async` function creates one, and dropping it cancels the work.

- `unsafe function fromStep(step: move (&mut FutureContext) => T | null): Future<T>`  
  Build a future from a function that returns null while it waits. The
  function tells the context when to call it again. Without a wish it
  runs again after other tasks made progress.
  
  Unsafe because the result must not refer to values the function owns.
- `function poll(self: &mut Future<T>, context: &mut FutureContext): T | null`  
  Continue the work. Returns null while it is unfinished.
- `function isFinished(self: &Future<T>): bool`

## std/core/interfaces

### Display

Append readable text. Template literals and `println` use this.

- `function format(self: &Self, out: &mut String): void`
- `function toString(self: &Self): String`

### Clone

Creates an independent copy. The compiler writes the methods of Clone,
Display, Equal, Ordered, and Hashable for types that declare them without
a body, by combining the fields.

- `function clone(self: &Self): Self`

### Equal

Enables `==` and `!=` on structs and enums with payloads.

- `function equals(self: &Self, other: &Self): bool`

### Ordered

A negative result orders `self` first. Enables `<`, `<=`, `>`, and `>=`.

- `function compare(self: &Self, other: &Self): i32`

### Add

The operators of a type: `+`, `-`, `*`, `/`, `%`, and `-` before a value.
They also enable `+=` and the others that change a variable. All numbers
have them, so generic functions can ask for `T extends Add & Multiply`.

- `function add(self: &Self, other: &Self): Self`

### Subtract

- `function subtract(self: &Self, other: &Self): Self`

### Multiply

- `function multiply(self: &Self, other: &Self): Self`

### Divide

- `function divide(self: &Self, other: &Self): Self`

### Remainder

- `function remainder(self: &Self, other: &Self): Self`

### Negate

- `function negate(self: &Self): Self`

### Scale

Enables `value * factor` and `factor * value` with another type, such as a
vector and a number.

- `function scale(self: &Self, factor: N): Self`

### Hashable

Equal values must return equal hashes for the same seed. Every run of a
program uses another one, so nobody can choose keys that collide in a map.
For several parts, the hash of one is the seed of the next:

return self.last.hash(self.first.hash(seed));

- `function hash(self: &Self, seed: u64): u64`

### Holder

Lends a value that it keeps somewhere else, such as on the heap. The methods
and fields of that value work on the holder as well, and `&holder` can be
passed where a `&T` is expected. A method `getMut(self: &mut Self): &mut T`
allows the same for changes.

- `function get(self: &Self): &T`

### Drop

Runs before the fields of a value are destroyed.

- `function drop(self: &mut Self): void`

### Iterator

`for (const item of iterator)` calls `next` until it returns null. The
methods that return iterators do nothing until those are used.

- `function next(self: &mut Self): T | null`
- `function map<U>(self: Self, change: (T) => U): Mapped<Self, T, U>`
- `function filter(self: Self, keep: (&T) => bool): Filtered<Self, T>`
- `function take(self: Self, count: usize): Taken<Self>`  
  The first items.
- `function skip(self: Self, count: usize): Skipped<Self>`  
  Everything but the first items.
- `function takeWhile(self: Self, test: (&T) => bool): TakenWhile<Self, T>`  
  Items up to the first one that fails a test.
- `function stepBy(self: Self, step: usize): Stepped<Self>`  
  The first item and every item `step` places after another.
- `function enumerate(self: Self): Counted<Self>`  
  Pairs of an index and an item.
- `function zip<J>(self: Self, other: J): Zipped<Self, J>`  
  Pairs with the items of another iterator, up to the shorter end.
- `function chain<J>(self: Self, other: J): Chained<Self, J>`  
  Continue with another iterator after this one.
- `function flatMap<J>(self: Self, change: (T) => J): Flattened<Self, T, J>`  
  The items of the iterators that a function returns for each item.
- `function collect(self: Self): Vector<T>`
- `function count(self: Self): usize`
- `function forEach(self: Self, visit: (T) => void): void`
- `function reduce<U>(self: Self, start: U, combine: (U, T) => U): U`  
  Combine all items into one value.
- `function find(self: &mut Self, test: (&T) => bool): T | null`  
  The first item that passes a test.
- `function findIndex(self: Self, test: (T) => bool): usize | null`  
  Position of the first item that passes a test.
- `function filterMap<U>(self: Self, change: (T) => U | null): Selected<Self, T, U>`  
  The items that a function returns, without the missing ones.
- `function skipWhile(self: Self, test: (&T) => bool): SkippedWhile<Self, T>`  
  The items from the first one on that fails a test.
- `function peekable(self: Self): Peekable<Self, T>`  
  An iterator that can show its next item before taking it.
- `function partition(self: Self, test: (&T) => bool): (Vector<T>, Vector<T>)`  
  The items that pass a test, and all others.
- `function minBy(self: Self, compare: (&T, &T) => i32): T | null`  
  The item that comes first in the order of a comparison.
- `function maxBy(self: Self, compare: (&T, &T) => i32): T | null`  
  The item that comes last in the order of a comparison.
- `function minByKey<K>(self: Self, key: (&T) => K): T | null`  
  The item for which a function returns the smallest or largest value, as
  in `people.minByKey((person) => person.age)`. The first one wins a tie.
- `function maxByKey<K>(self: Self, key: (&T) => K): T | null`
- `function min(self: Self): T | null`  
  The smallest and largest item. The first one wins a tie.
- `function max(self: Self): T | null`
- `function last(self: Self): T | null`  
  The last item.
- `function some(self: Self, test: (T) => bool): bool`
- `function every(self: Self, test: (T) => bool): bool`

### ThreadSafe

Other threads can use the value. The compiler derives this from the parts
of a type. Types with raw pointers assert it with `unsafe extend`.

### Integer

Satisfied by built-in types only.

### Float

### Simd

Vectors with lanes of a type.

### Copy

## std/core/intrinsics

Operations the compiler implements directly. Safe wrappers live elsewhere.

```doom
function sizeOf<T>(): usize
```

```doom
function alignOf<T>(): usize
```

```doom
function needsDrop<T>(): bool
```

Whether something happens when a value of this type is destroyed.

```doom
function typeName<T>(): str
```

```doom
function minValue<T>(): T
```

```doom
function maxValue<T>(): T
```

```doom
function panic(message: str): never
```

```doom
function assert(condition: bool, message: str): void
```

Stop the program unless a condition holds.

```doom
function copyOf<T>(value: &T): T
```

A copy of a copyable value, or the result of its `clone` method.

```doom
function requireStatic<T>(value: &T): void
```

Reject values that borrow from something the program could destroy.

```doom
function requireApart<F>(visitor: F): void
```

Reject calls whose function, given by this parameter, returns references
to its arguments, because others can change them afterwards.

```doom
function forget<T>(value: T): void
```

Keep a value from being destroyed, for example after a copy of its bytes
took over.

```doom
unsafe function dropInPlace<T>(place: *mut T): void
```

Destroy the value at a place, which is uninitialized afterwards.

```doom
unsafe function pointerRead<T>(place: *const T): T
```

Move the value out of a place, which is uninitialized afterwards.

```doom
unsafe function pointerWrite<T>(place: *mut T, value: T): void
```

Move a value to a place without destroying what is there.

```doom
unsafe function pointerAdd<T>(place: *mut T, count: usize): *mut T
```

The place that comes a number of elements later.

```doom
unsafe function volatileRead<T>(place: *const T): T
```

Accesses that the compiler neither removes nor moves, for the registers of
devices.

```doom
unsafe function volatileWrite<T>(place: *mut T, value: T): void
```

```doom
unsafe function sliceFrom<T>(place: *const T, length: usize): []T
```

View elements in memory as a slice. They must live as long as it is used.

```doom
unsafe function mutSliceFrom<T>(place: *mut T, length: usize): []mut T
```

```doom
unsafe function strFrom(place: *const u8, length: usize): str
```

View bytes in memory as text. They must be valid UTF-8.

```doom
unsafe function bitCast<T, U>(value: T): U
```

The bytes of a value as another type of the same size.

```doom
function truncate<U, T>(value: T): U
```

Integer operations that do not trap

```doom
function wrappingAdd<T>(left: T, right: T): T
```

```doom
function wrappingSub<T>(left: T, right: T): T
```

```doom
function wrappingMul<T>(left: T, right: T): T
```

```doom
function multiplyHigh(left: u64, right: u64): u64
```

The upper 64 bits of a product of 128 bits.

```doom
function addOverflow<T>(left: T, right: T, out: *mut T): bool
```

```doom
function subOverflow<T>(left: T, right: T, out: *mut T): bool
```

```doom
function mulOverflow<T>(left: T, right: T, out: *mut T): bool
```

```doom
function countOnes<T>(value: T): u32
```

```doom
function leadingZeros<T>(value: T): u32
```

```doom
function trailingZeros<T>(value: T): u32
```

```doom
function simdSplat<V, T>(value: T): V
```

Vectors. A mask has all bits of a lane set or cleared.

```doom
function simdEqual<V>(left: V, right: V): V
```

```doom
function simdLess<V>(left: V, right: V): V
```

```doom
function simdAtMost<V>(left: V, right: V): V
```

```doom
function simdAnd<V>(left: V, right: V): V
```

```doom
function simdOr<V>(left: V, right: V): V
```

```doom
function simdNot<V>(mask: V): V
```

```doom
function simdSelect<V>(mask: V, left: V, right: V): V
```

```doom
function simdShiftLeft<V>(value: V, count: u32): V
```

```doom
function simdShiftRight<V>(value: V, count: u32): V
```

```doom
unsafe function atomicLoad<T>(place: *const T): T
```

Sequentially consistent atomics

```doom
unsafe function atomicStore<T>(place: *mut T, value: T): void
```

```doom
unsafe function atomicSwap<T>(place: *mut T, value: T): T
```

```doom
unsafe function atomicAdd<T>(place: *mut T, value: T): T
```

```doom
unsafe function atomicSub<T>(place: *mut T, value: T): T
```

```doom
unsafe function atomicAnd<T>(place: *mut T, value: T): T
```

```doom
unsafe function atomicOr<T>(place: *mut T, value: T): T
```

```doom
unsafe function atomicCompareSwap<T>(place: *mut T, expected: T, value: T): T
```

```doom
function atomicFence(): void
```

## std/core/iterators

Iterators that change the items of other iterators, and ranges.

### Range

```doom
export struct Range<T> implements Clone, Equal {
    start: T;
    end: T;
    inclusive: bool;
}
```

The integers of `start..end`, or of `start..=end` with the end.

### `extend<T extends Integer> Range<T> implements Iterator<T>`

- `function next(self: &mut Range<T>): T | null`
- `function isEmpty(self: &Range<T>): bool`
- `function has(self: &Range<T>, value: T): bool`
- `function reverse(self: Range<T>): Reversed<T>`  
  The same integers from the last to the first.

### `extend<T extends Display> Range<T> implements Display`

- `function format(self: &Range<T>, out: &mut String): void`

### Reversed

```doom
export struct Reversed<T> {
    range: Range<T>;
}
```

### `extend<T extends Integer> Reversed<T> implements Iterator<T>`

- `function next(self: &mut Reversed<T>): T | null`

### Mapped

```doom
export struct Mapped<I, T, U> {
    source: I;
    change: (T) => U;
}
```

### `extend<I extends Iterator<T>, T, U> Mapped<I, T, U> implements Iterator<U>`

- `function next(self: &mut Mapped<I, T, U>): U | null`

### Filtered

```doom
export struct Filtered<I, T> {
    source: I;
    keep: (&T) => bool;
}
```

### `extend<I extends Iterator<T>, T> Filtered<I, T> implements Iterator<T>`

- `function next(self: &mut Filtered<I, T>): T | null`

### Taken

```doom
export struct Taken<I> {
    source: I;
    left: usize;
}
```

### `extend<I extends Iterator<T>, T> Taken<I> implements Iterator<T>`

- `function next(self: &mut Taken<I>): T | null`

### Skipped

```doom
export struct Skipped<I> {
    source: I;
    left: usize;
}
```

### `extend<I extends Iterator<T>, T> Skipped<I> implements Iterator<T>`

- `function next(self: &mut Skipped<I>): T | null`

### TakenWhile

```doom
export struct TakenWhile<I, T> {
    source: I;
    test: (&T) => bool;
    done: bool;
}
```

### `extend<I extends Iterator<T>, T> TakenWhile<I, T> implements Iterator<T>`

- `function next(self: &mut TakenWhile<I, T>): T | null`

### Stepped

```doom
export struct Stepped<I> {
    source: I;
    step: usize;
    first: bool;
}
```

### `extend<I extends Iterator<T>, T> Stepped<I> implements Iterator<T>`

- `function next(self: &mut Stepped<I>): T | null`

### Counted

```doom
export struct Counted<I> {
    source: I;
    index: usize;
}
```

### `extend<I extends Iterator<T>, T> Counted<I> implements Iterator<(usize, T)>`

- `function next(self: &mut Counted<I>): (usize, T) | null`

### Zipped

```doom
export struct Zipped<I, J> {
    left: I;
    right: J;
}
```

### `extend<I extends Iterator<A>, J extends Iterator<B>, A, B> Zipped<I, J> implements Iterator<(A, B)>`

- `function next(self: &mut Zipped<I, J>): (A, B) | null`

### Chained

```doom
export struct Chained<I, J> {
    first: I;
    second: J;
    inSecond: bool;
}
```

### `extend<I extends Iterator<T>, J extends Iterator<T>, T> Chained<I, J> implements Iterator<T>`

- `function next(self: &mut Chained<I, J>): T | null`

### SliceIterator

```doom
export struct SliceIterator<T> implements Iterator<&T> {
    items: []T;
}
```

References to the items of a slice.

- `function next(self: &mut SliceIterator<T>): (&T) | null`
- `function reverse(self: SliceIterator<T>): BackwardIterator<T>`  
  The same items from the last to the first.

### MutableIterator

```doom
export struct MutableIterator<T> implements Iterator<&mut T> {
    items: []mut T;
}
```

References to the items of a slice that can change them.

- `function next(self: &mut MutableIterator<T>): (&mut T) | null`

### BackwardIterator

```doom
export struct BackwardIterator<T> implements Iterator<&T> {
    items: []T;
}
```

- `function next(self: &mut BackwardIterator<T>): (&T) | null`

### Chunks

```doom
export struct Chunks<T> implements Iterator<[]T> {
    items: []T;
    size: usize;
}
```

- `function next(self: &mut Chunks<T>): []T | null`

### Windows

```doom
export struct Windows<T> implements Iterator<[]T> {
    items: []T;
    size: usize;
}
```

- `function next(self: &mut Windows<T>): []T | null`

### Flattened

```doom
export struct Flattened<I, T, J> {
    source: I;
    change: (T) => J;
    current: J | null;
}
```

The items of the iterators that a function returns, one after the other.

### `extend<I extends Iterator<T>, T, J extends Iterator<U>, U> Flattened<I, T, J> implements Iterator<U>`

- `function next(self: &mut Flattened<I, T, J>): U | null`

### Selected

```doom
export struct Selected<I, T, U> {
    source: I;
    change: (T) => U | null;
}
```

### `extend<I extends Iterator<T>, T, U> Selected<I, T, U> implements Iterator<U>`

- `function next(self: &mut Selected<I, T, U>): U | null`

### SkippedWhile

```doom
export struct SkippedWhile<I, T> {
    source: I;
    test: (&T) => bool;
    started: bool;
}
```

### `extend<I extends Iterator<T>, T> SkippedWhile<I, T> implements Iterator<T>`

- `function next(self: &mut SkippedWhile<I, T>): T | null`

### Peekable

```doom
export struct Peekable<I, T> {
    source: I;
    ahead: T | null;
    isLoaded: bool;
}
```

### `extend<I extends Iterator<T>, T> Peekable<I, T> implements Iterator<T>`

- `function next(self: &mut Peekable<I, T>): T | null`
- `function peek(self: &mut Peekable<I, T>): (&T) | null`  
  The next item, which stays in the iterator.
- `function nextIf(self: &mut Peekable<I, T>, test: (&T) => bool): T | null`  
  The next item if it passes a test. Another item stays in the iterator.

### `extend<I extends Iterator<T>, T extends Ordered> I`

- `function sorted(self: I): Vector<T>`  
  All items from the smallest to the largest.

### `extend<I extends Iterator<&T>, T extends Clone> I`

- `function cloned(self: I): Mapped<I, &T, T>`  
  Copies of the items that references point to.

### `extend<I extends Iterator<Result<T, E>>, T, E> I`

- `function collectResults(self: I): Result<Vector<T>, E>`  
  The values of all results, or the first error, after which nothing more
  is taken from the iterator.

### `extend<I extends Iterator<(K, V)>, K extends Hashable, V> I`

- `function collectMap(self: I): Map<K, V>`  
  A map of keys and values, of which the last one counts for each key.

### `extend<I extends Iterator<T>, T> I`

- `function groupBy<K extends Hashable>(self: I, key: (&T) => K): Map<K, Vector<T>>`  
  The items by the key that a function returns, each group in order.
- `function sortedBy(self: I, compare: (&T, &T) => i32): Vector<T>`  
  All items in the order of a function that returns a negative number if the
  first of two items comes before the second.
- `function sortedByKey<K extends Ordered>(self: I, key: (&T) => K): Vector<T>`  
  All items in the order of a part of them, such as their name.

### `extend<I extends Iterator<T>, T extends Display> I`

- `function join(self: I, separator: str): String`  
  The text of all items with a separator between them.

### `extend<I extends Iterator<T>, T extends Integer> I`

- `function sum(self: I): T`  
  Add numbers. The sum of nothing is zero.
- `function product(self: I): T`  
  Multiply numbers. The product of nothing is one.

### `extend<I extends Iterator<&T>, T extends Integer> I`

- `function sum(self: I): T`  
  Add numbers. The sum of nothing is zero.
- `function product(self: I): T`  
  Multiply numbers. The product of nothing is one.

### `extend<I extends Iterator<T>, T extends Float> I`

- `function sum(self: I): T`  
  Add numbers. The sum of nothing is zero.
- `function product(self: I): T`  
  Multiply numbers. The product of nothing is one.

### `extend<I extends Iterator<&T>, T extends Float> I`

- `function sum(self: I): T`  
  Add numbers. The sum of nothing is zero.
- `function product(self: I): T`  
  Multiply numbers. The product of nothing is one.

### `extend<I extends Iterator<T>, T> &mut I implements Iterator<T>`

- `function next(self: &mut &mut I): T | null`

## std/core/lines

The bytes that a buffered reader has, and the lines in them.

### LineBuffer

```doom
export struct LineBuffer {
    bytes: Vector<u8>;
    start: usize;
    isTooLong: bool;
}
```

- `function new(limit: usize): LineBuffer`
- `function rest(self: &LineBuffer): []u8`  
  What nobody took yet.
- `function compact(self: &mut LineBuffer): void`  
  Forget what was taken, to have space for another piece.
- `function takeLine(self: &mut LineBuffer, ended: bool): Result<String | null, IoError>`  
  Take the next line without its ending. Null means that more bytes are
  needed, and at the end that there are no more lines.
- `function takeExactly(self: &mut LineBuffer, count: usize): Vector<u8> | null`  
  Take exactly `count` bytes, or null if more are needed.
- `function takeSome(self: &mut LineBuffer, limit: usize, out: &mut Vector<u8>): usize`  
  Move up to `limit` bytes to another list and return their number.

## std/core/numbers

```doom
export function hashSeed(): u64
```

The seed for hashes of new maps. Compile-time code always gets the same.

```doom
export function mixHash(value: u64): u64
```

Finalizer from SplitMix64. Always gives the same result for a number.

```doom
export function foldedProduct(left: u64, right: u64): u64
```

Both halves of a product of 128 bits.

```doom
export function hashWords(first: u64, second: u64, seed: u64): u64
```

Hash two words. Without the seed, nobody can tell which ones collide.

```doom
export function formatUnsigned(value: u64, base: u64, out: &mut String): void
```

Append digits in a base from 2 to 36.

### `extend u128 implements Display`

- `function format(self: &u128, out: &mut String): void`

### `extend i128 implements Display`

- `function format(self: &i128, out: &mut String): void`

### `extend<T extends Integer> T implements Clone, Display, Ordered, Hashable, Equal`

- `function clone(self: &T): T`
- `function format(self: &T, out: &mut String): void`
- `function compare(self: &T, other: &T): i32`
- `function equals(self: &T, other: &T): bool`
- `function hash(self: &T, seed: u64): u64`
- `function min(self: T, other: T): T`
- `function max(self: T, other: T): T`
- `function clamp(self: T, low: T, high: T): T`
- `function abs(self: T): T`  
  The distance from zero. Traps for the smallest signed value.
- `function pow(self: T, exponent: u32): T`  
  Integer power by repeated squaring. Traps on overflow.
- `function checkedPow(self: T, exponent: u32): T | null`  
  Integer power that returns null instead of trapping on overflow.
- `function isPowerOfTwo(self: T): bool`
- `function nextPowerOfTwo(self: T): T | null`  
  The smallest power of two that is not below the number, or null when it
  does not fit into the type.
- `function rotateLeft(self: T, count: u32): T`  
  Move bits past one end back in at the other.
- `function rotateRight(self: T, count: u32): T`
- `function countOnes(self: T): u32`  
  Number of bits that are one.
- `function leadingZeros(self: T): u32`  
  Number of zeros before the highest bit that is one.
- `function trailingZeros(self: T): u32`  
  Number of zeros after the lowest bit that is one.
- `function formatAs(self: T, out: &mut String, notation: u32): void`  
  Append the notation of a template: 1 and 2 for `${value:x}` and
  `${value:X}`, 3 for `b`, 4 for `o`, and 5 for the character of `c`.
  Negative numbers show their bits.
- `function toBase(self: T, base: u32): String`  
  Text in a base from 2 to 36.
- `function checkedAdd(self: T, other: T): T | null`  
  Arithmetic that returns null instead of trapping on overflow.
- `function checkedSub(self: T, other: T): T | null`
- `function checkedMul(self: T, other: T): T | null`
- `function wrappingAdd(self: T, other: T): T`  
  Arithmetic that drops the bits that do not fit.
- `function wrappingSub(self: T, other: T): T`
- `function wrappingMul(self: T, other: T): T`
- `function saturatingAdd(self: T, other: T): T`  
  Arithmetic that stops at the nearest limit of the type.
- `function saturatingSub(self: T, other: T): T`
- `function saturatingMul(self: T, other: T): T`

```doom
export function appendFixed(value: f64, places: u32, out: &mut String): void
```

### `extend f64 implements Clone, Display, Ordered, Equal`

- `function clone(self: &f64): f64`
- `function format(self: &f64, out: &mut String): void`
- `function toFixed(self: f64, places: u32): String`  
  Text with a fixed number of decimal places.
- `function compare(self: &f64, other: &f64): i32`
- `function equals(self: &f64, other: &f64): bool`
- `function isNaN(self: f64): bool`
- `function toBits(self: f64): u64`

### `extend f32 implements Clone, Display, Ordered, Equal`

- `function clone(self: &f32): f32`
- `function format(self: &f32, out: &mut String): void`
- `function toFixed(self: f32, places: u32): String`
- `function compare(self: &f32, other: &f32): i32`
- `function equals(self: &f32, other: &f32): bool`
- `function isNaN(self: f32): bool`
- `function toBits(self: f32): u32`

### `extend<T extends Float> T`

- `function sqrt(self: T): T`
- `function floor(self: T): T`
- `function ceil(self: T): T`
- `function round(self: T): T`  
  Halfway cases round away from zero.
- `function trunc(self: T): T`
- `function sin(self: T): T`  
  Angles are in radians.
- `function cos(self: T): T`
- `function tan(self: T): T`
- `function asin(self: T): T`
- `function acos(self: T): T`
- `function atan(self: T): T`
- `function exp(self: T): T`
- `function log(self: T): T`  
  Natural logarithm.
- `function log2(self: T): T`
- `function log10(self: T): T`
- `function cbrt(self: T): T`
- `function abs(self: T): T`
- `function pow(self: T, exponent: T): T`
- `function atan2(self: T, x: T): T`  
  The angle of the point (x, self).
- `function hypot(self: T, other: T): T`
- `function isFinite(self: T): bool`
- `function min(self: T, other: T): T`
- `function max(self: T, other: T): T`
- `function clamp(self: T, low: T, high: T): T`

### `extend bool implements Clone, Display, Ordered, Hashable, Equal`

- `function clone(self: &bool): bool`
- `function format(self: &bool, out: &mut String): void`
- `function compare(self: &bool, other: &bool): i32`
- `function equals(self: &bool, other: &bool): bool`
- `function hash(self: &bool, seed: u64): u64`

## std/core/option

### Option

```doom
export enum Option<T> implements Clone {
    None,
    Some(value: T),
}
```

`T | null` is another spelling of `Option<T>`, and `null` of `None`.

- `function isSome(self: &Option<T>): bool`
- `function isNone(self: &Option<T>): bool`
- `function expect(self: Option<T>, message: str): T`  
  Return the value or stop the program with a message.
- `function okOr<E>(self: Option<T>, error: E): Result<T, E>`
- `function map<U>(self: Option<T>, change: once (T) => U): U | null`
- `function andThen<U>(self: Option<T>, change: once (T) => U | null): U | null`  
  Continue with another operation that can have no result.
- `function filter(self: Option<T>, test: once (&T) => bool): T | null`  
  The value when it passes a test.
- `function asRef(self: &Option<T>): (&T) | null`  
  A reference to the value inside, as in `node.next.asRef().map((next) => next.value)`.
- `function asMut(self: &mut Option<T>): (&mut T) | null`  
  A reference that can change the value inside.
- `function take(self: &mut Option<T>): T | null`  
  Move the value out and leave null behind.

### `extend<T extends Clone, E> Result<&T, E>`

- `function cloned(self: Result<&T, E>): Result<T, E>`  
  The same for a value or an error, as in `prices.get("tea").okOr(Missing).cloned()`.

### `extend<T extends Clone> Option<&T>`

- `function cloned(self: Option<&T>): T | null`  
  A copy of the value that a reference points to, as in
  `names.first().cloned()`.

### `extend<T extends Equal> Option<T> implements Equal`

- `function equals(self: &Option<T>, other: &Option<T>): bool`

### Result

```doom
export enum Result<T, E> implements Clone, Equal {
    Ok(value: T),
    Err(error: E),
}
```

- `function isOk(self: &Result<T, E>): bool`
- `function isErr(self: &Result<T, E>): bool`
- `function ok(self: Result<T, E>): T | null`
- `function err(self: Result<T, E>): E | null`
- `function andThen<U>(self: Result<T, E>, change: once (T) => Result<U, E>): Result<U, E>`  
  Continue with another operation that can fail.
- `function expect(self: Result<T, E>, message: str): T`
- `function map<U>(self: Result<T, E>, change: once (T) => U): Result<U, E>`
- `function mapErr<F>(self: Result<T, E>, change: once (E) => F): Result<T, F>`

### `extend<T, E extends Display> Result<T, E>`

- `function fail(self: &Result<T, E>): String`  
  The message of the panic that `!` causes.

```doom
export function finishMain<T, E extends Display>(result: Result<T, E>): i32
```

Report the error of a `main` function that returns a Result.

### `extend<T extends Display> Option<T> implements Display`

- `function format(self: &Option<T>, out: &mut String): void`

### `extend<T extends Display, E extends Display> Result<T, E> implements Display`

- `function format(self: &Result<T, E>, out: &mut String): void`

### `extend<T extends Hashable> Option<T> implements Hashable`

- `function hash(self: &Option<T>, seed: u64): u64`

### `extend<T extends Ordered> Option<T> implements Ordered`

- `function compare(self: &Option<T>, other: &Option<T>): i32`

## std/core/slices

```doom
export const sliceMarker = 0
```

### `extend<T> []T`

- `function isEmpty(self: []T): bool`
- `function get(self: []T, index: usize): (&T) | null`
- `function first(self: []T): (&T) | null`
- `function last(self: []T): (&T) | null`
- `function indexOf<Q = T>(self: []T, value: &Q): usize | null`  
  Offset of the first element equal to a value.
- `function contains<Q = T>(self: []T, value: &Q): bool`
- `function toVector(self: []T): Vector<T>`  
  Copy the elements into a new vector.
- `function iterate(self: []T): SliceIterator<T>`  
  Iterate lazily over references to the items.
- `function forEach(self: []T, visit: (&T) => void): void`
- `function map<U>(self: []T, change: (&T) => U): Vector<U>`
- `function reduce<U>(self: []T, start: U, combine: (U, &T) => U): U`
- `function some(self: []T, test: (&T) => bool): bool`
- `function every(self: []T, test: (&T) => bool): bool`
- `function find(self: []T, test: (&T) => bool): (&T) | null`  
  The first element that passes a test.
- `function findIndex(self: []T, test: (&T) => bool): usize | null`  
  Offset of the first element that passes a test.
- `function startsWith(self: []T, prefix: []T): bool`
- `function endsWith(self: []T, suffix: []T): bool`
- `function min(self: []T): (&T) | null`  
  The smallest and largest element. The first one wins a tie.
- `function max(self: []T): (&T) | null`
- `function minBy(self: []T, compare: (&T, &T) => i32): (&T) | null`  
  The element that comes first in the order of a comparison.
- `function maxBy(self: []T, compare: (&T, &T) => i32): (&T) | null`  
  The element that comes last in the order of a comparison.
- `function minByKey<K>(self: []T, key: (&T) => K): (&T) | null`  
  The element for which a function returns the smallest or largest value.
- `function maxByKey<K>(self: []T, key: (&T) => K): (&T) | null`
- `function sum(self: []T): T`  
  Add numbers. The sum of nothing is zero.
- `function chunks(self: []T, size: usize): Chunks<T>`  
  Consecutive pieces of a length. The last one can be shorter.
- `function windows(self: []T, size: usize): Windows<T>`  
  Every piece of a length, each one element after the last.
- `function binarySearch(self: []T, compare: (&T) => i32): usize | null`  
  Index of a match in a slice ordered by the same comparison.
- `function join(self: []T, separator: str): String`  
  Join displayed elements with a separator.

### `extend<T extends Clone> []T`

- `function filter(self: []T, keep: (&T) => bool): Vector<T>`  
  Clones of the items that pass a test. `iterate().filter(...)` visits
  them without cloning.

### `extend<T extends Display> []T implements Display`

- `function format(self: &[]T, out: &mut String): void`

### `extend<T extends Equal> []T implements Equal`

- `function equals(self: &[]T, other: &[]T): bool`

### `extend<T extends Hashable> []T implements Hashable`

- `function hash(self: &[]T, seed: u64): u64`

### `extend<T extends Ordered> []T implements Ordered`

- `function compare(self: &[]T, other: &[]T): i32`

### `extend<T extends Ordered> [T; _] implements Ordered`

- `function compare(self: &Self, other: &Self): i32`

### `extend<T extends Clone> [T; _] implements Clone`

- `function clone(self: &Self): Self`

### `extend<T extends Display> [T; _] implements Display`

- `function format(self: &Self, out: &mut String): void`

### `extend<T extends Hashable> [T; _] implements Hashable`

- `function hash(self: &Self, seed: u64): u64`

### `extend<T extends Equal> [T; _] implements Equal`

- `function equals(self: &Self, other: &Self): bool`

### `extend<T> []mut T`

- `function iterateMut(self: []mut T): MutableIterator<T>`  
  Iterate lazily over references that can change the items, for example
  to find one: `users.iterateMut().find((user) => user.id == id)`.
- `function getMut(self: []mut T, index: usize): (&mut T) | null`  
  References that can change one item.
- `function firstMut(self: []mut T): (&mut T) | null`
- `function lastMut(self: []mut T): (&mut T) | null`
- `function swap(self: []mut T, left: usize, right: usize): void`
- `function reverse(self: []mut T): void`
- `function fill(self: []mut T, value: T): void`
- `function copyFrom(self: []mut T, source: []T): void`  
  Copy elements from a slice of the same length.
- `function sortBy(self: []mut T, compare: (&T, &T) => i32): void`  
  Stable sort by a comparison that returns a negative, zero, or positive
  result. Allocates scratch space for all elements.
- `function sortByKey<K>(self: []mut T, key: (&T) => K): void`  
  Stable sort by what a function returns for each element.
- `function sort(self: []mut T): void`  
  Sort elements that implement Ordered.

## std/core/text

```doom
export function findBytes(bytes: []u8, wanted: []u8): usize
```

Offset of the first occurrence, or the length without one.

```doom
export function hashBytes(bytes: []u8, seed: u64): u64
```

A fast hash for maps, which depends on a seed. `std/hash` has hashes that
other programs know.

```doom
export function wordAt(bytes: []u8, at: usize): u64
```

Eight bytes in the order of the machine.

```doom
export function utf8Width(bytes: []u8, index: usize): usize
```

Byte length of the valid UTF-8 character at an index, or zero.

```doom
export function invalidUtf8Offset(bytes: []u8): usize | null
```

Offset of the first malformed sequence, or null for valid text.

```doom
export function isUtf8(bytes: []u8): bool
```

### `extend str implements Clone, Display, Equal, Ordered, Hashable`

- `function clone(self: &str): str`
- `function format(self: &str, out: &mut String): void`
- `function equals(self: &str, other: &str): bool`
- `function compare(self: &str, other: &str): i32`
- `function hash(self: &str, seed: u64): u64`
- `function isEmpty(self: str): bool`
- `function bytes(self: str): []u8`
- `function toString(self: &str): String`
- `function startsWith(self: str, prefix: str): bool`
- `function endsWith(self: str, suffix: str): bool`
- `function indexOfFrom(self: str, needle: str, start: usize): usize | null`  
  Byte offset of the first match at or after a position.
- `function indexOf(self: str, needle: str): usize | null`
- `function lastIndexOf(self: str, needle: str): usize | null`
- `function contains(self: str, needle: str): bool`
- `function trim(self: str): str`  
  Remove ASCII whitespace from both ends.
- `function trimStart(self: str): str`
- `function trimEnd(self: str): str`
- `function stripPrefix(self: str, prefix: str): str | null`
- `function stripSuffix(self: str, suffix: str): str | null`
- `function split(self: str, separator: str): Split`  
  Iterate over the pieces between separators. Empty pieces are kept.
- `function splitWhere(self: str, test: (u32) => bool): SplitWhere`  
  Iterate over the pieces between all characters that pass a test, such as
  `text.splitWhere((c) => c == ',' || c == ';')`. Empty pieces are kept.
- `function splitOnce(self: str, separator: str): (str, str) | null`  
  The parts before and after the first separator, or null without one.
- `function words(self: str): Words`  
  Iterate over the pieces between runs of spaces and line breaks.
- `function equalsIgnoreCase(self: str, other: str): bool`  
  Whether texts are equal apart from the case of ASCII letters.
- `function lines(self: str): Lines`  
  Iterate over lines without their LF or CRLF endings.
- `function chars(self: str): Chars`  
  Iterate over Unicode scalar values.
- `function concat(self: str, other: str): String`  
  This text followed by another.
- `function replace(self: str, from: str, to: str): String`
- `function repeat(self: str, count: usize): String`
- `function toUpperAscii(self: str): String`
- `function toLowerAscii(self: str): String`
- `function padStart(self: str, width: usize, fill: str = " "): String`  
  Fill up to a width counted in Unicode scalar values.
- `function padEnd(self: str, width: usize, fill: str = " "): String`
- `function parseI64(self: str): i64 | null`  
  Parse a decimal integer with an optional sign.
- `function parseU64(self: str): u64 | null`
- `function parseU64Base(self: str, base: u32): u64 | null`  
  Parse digits in a base from 2 to 36 without a sign or prefix.
- `function parseInteger<T extends Integer>(self: str, base: u32 = 10): T | null`  
  Parse an integer of any type, as in `text.parseInteger<u8>()`. It can start
  with a sign, and has digits in a base from 2 to 36. Null when the number does
  not fit.
- `function parseI32(self: str): i32 | null`
- `function parseF64(self: str): f64 | null`  
  Parse decimal notation with an optional fraction and exponent.

### Words

```doom
export struct Words implements Iterator<str> {}
```

- `function next(self: &mut Words): str | null`

### Split

```doom
export struct Split implements Iterator<str> {}
```

- `function next(self: &mut Split): str | null`

### SplitWhere

```doom
export struct SplitWhere implements Iterator<str> {}
```

- `function next(self: &mut SplitWhere): str | null`

### Lines

```doom
export struct Lines implements Iterator<str> {}
```

- `function next(self: &mut Lines): str | null`

### Chars

```doom
export struct Chars implements Iterator<u32> {
    readonly offset: usize;
}
```

- `function next(self: &mut Chars): u32 | null`
- `function count(self: Chars): usize`  
  Number of remaining scalar values.

## std/core/tuples

Tuples compare, hash, and print like their items in order.

```doom
export const tupleMarker = 0
```

### `extend<A extends Clone, B extends Clone> (A, B) implements Clone`

- `function clone(self: &(A, B)): (A, B)`

### `extend<A extends Equal, B extends Equal> (A, B) implements Equal`

- `function equals(self: &(A, B), other: &(A, B)): bool`

### `extend<A extends Ordered, B extends Ordered> (A, B) implements Ordered`

- `function compare(self: &(A, B), other: &(A, B)): i32`

### `extend<A extends Hashable, B extends Hashable> (A, B) implements Hashable`

- `function hash(self: &(A, B), seed: u64): u64`

### `extend<A extends Display, B extends Display> (A, B) implements Display`

- `function format(self: &(A, B), out: &mut String): void`

### `extend<A extends Clone, B extends Clone, C extends Clone> (A, B, C) implements Clone`

- `function clone(self: &(A, B, C)): (A, B, C)`

### `extend<A extends Equal, B extends Equal, C extends Equal> (A, B, C) implements Equal`

- `function equals(self: &(A, B, C), other: &(A, B, C)): bool`

### `extend<A extends Ordered, B extends Ordered, C extends Ordered> (A, B, C) implements Ordered`

- `function compare(self: &(A, B, C), other: &(A, B, C)): i32`

### `extend<A extends Hashable, B extends Hashable, C extends Hashable> (A, B, C) implements Hashable`

- `function hash(self: &(A, B, C), seed: u64): u64`

### `extend<A extends Display, B extends Display, C extends Display> (A, B, C) implements Display`

- `function format(self: &(A, B, C), out: &mut String): void`

### `extend<A extends Clone, B extends Clone, C extends Clone, D extends Clone> (A, B, C, D) implements Clone`

- `function clone(self: &(A, B, C, D)): (A, B, C, D)`

### `extend<A extends Equal, B extends Equal, C extends Equal, D extends Equal> (A, B, C, D) implements Equal`

- `function equals(self: &(A, B, C, D), other: &(A, B, C, D)): bool`

### `extend<A extends Ordered, B extends Ordered, C extends Ordered, D extends Ordered> (A, B, C, D) implements Ordered`

- `function compare(self: &(A, B, C, D), other: &(A, B, C, D)): i32`

### `extend<A extends Hashable, B extends Hashable, C extends Hashable, D extends Hashable> (A, B, C, D) implements Hashable`

- `function hash(self: &(A, B, C, D), seed: u64): u64`

### `extend<A extends Display, B extends Display, C extends Display, D extends Display> (A, B, C, D) implements Display`

- `function format(self: &(A, B, C, D), out: &mut String): void`

## std/core/unicode

Tables of Unicode 17.0.0 for std/unicode, written by tools/unicode.py.

The data comes from the Unicode Character Database, copyright 1991-2025
Unicode, Inc., under the Unicode License V3: https://www.unicode.org/license.txt

```doom
export const UPPER: [(u32, u32, u32, i32); 204]
```

First, last, step, and the way to the upper case.

```doom
export const LOWER: [(u32, u32, u32, i32); 186]
```

First, last, step, and the way to the lower case.

```doom
export const SPECIAL_UPPER: [(u32, str); 102]
```

Characters with several others as their upper case.

```doom
export const SPECIAL_LOWER: [(u32, str); 1] = [ (304, "\u{69}\u{307}"), ]
```

The same for the lower case.

```doom
export const SPECIAL_FOLD: [(u32, str); 298]
```

Characters that compare as something other than their lower case.

```doom
export const IS_UPPER: [(u32, u32, u32, i32); 168]
```

First, last, and step of upper case letters.

```doom
export const IS_LOWER: [(u32, u32, u32, i32); 193]
```

First, last, and step of lower case letters.

```doom
export const KINDS: [(u32, u32, u32); 1598]
```

First, last, and 1 for letters, 2 marks, 3 numbers, 4 punctuation, 5 symbols.

```doom
export const WIDTHS: [(u32, u32, u32); 500]
```

First, last, and the columns in a terminal, unless it is 1.

```doom
export const BREAKS: [(u32, u32, u32); 833]
```

First, last, and the class for the rules about grapheme clusters: the class in
4 bits, the part of a conjunct in 2, and one for pictures.

```doom
export const COMBINING: [(u32, u32, u32); 403]
```

First, last, and combining class.

```doom
export const PARTS: [(u32, u32, u32); 2081]
```

Characters with their one or two canonical parts.

```doom
export const PAIRS: [(u32, u32, u32); 961]
```

Two parts and the character that they form.

## std/crypto

Message authentication, passwords, encryption with a shared key, signatures,
and keys that two sides agree on. The time of these functions does not
depend on secret values, except for scrypt, whose memory accesses do.

For connections use `std/tls`, and for random keys `secureBytes` from
`std/random`.

```doom
export function constantTimeEquals(left: []u8, right: []u8): bool
```

Whether two texts are equal, in a time that does not tell where they differ.

### Hmac

```doom
export struct Hmac implements Clone {}
```

Authenticate a message with a secret key: HMAC with SHA-256.

- `function new(key: []u8): Hmac`
- `function sign(key: []u8, message: []u8): [u8; 32]`  
  The code of one message. Compare codes with `constantTimeEquals`.
- `function update(self: &mut Hmac, bytes: []u8): void`
- `function finish(self: Hmac): [u8; 32]`

```doom
export function keyFromPassword(password: []u8, salt: []u8, rounds: u32, out: []mut u8): void
```

Fill a key from a password: PBKDF2 with HMAC and SHA-256. Use a random salt
of 16 bytes for each password, and at least 600000 rounds. To store
passwords, use `hashPassword`.

```doom
export function deriveKey(secret: []u8, salt: []u8, purpose: []u8, out: []mut u8): void
```

Fill keys from a secret that is already random: HKDF with SHA-256. The
purpose separates keys from the same secret. At most 8160 bytes.

```doom
export function encrypt(key: &[u8; 32], nonce: &[u8; 12], extra: []u8, message: []u8): Vector<u8>
```

Encrypt a message: ChaCha20 and Poly1305, following RFC 8439. The result is
16 bytes longer, and detects every change. `extra` is protected against
changes too, but not part of the result.

Never use a nonce twice with the same key: count messages, or make a new
key for each.

```doom
export function decrypt(key: &[u8; 32], nonce: &[u8; 12], extra: []u8, sealed: []u8): Vector<u8> | null
```

Decrypt the result of `encrypt`. Null when the key, nonce, or `extra` are
different, or someone changed the bytes.

## std/csv

Comma-separated values from RFC 4180.

### CsvReader

```doom
export struct CsvReader implements Iterator<Vector<String>> {}
```

Yields one record at a time. Quoted fields can contain separators, line
breaks, and doubled quotes.

- `function new(text: str): CsvReader`
- `function withSeparator(text: str, separator: u8): CsvReader`
- `function next(self: &mut CsvReader): Vector<String> | null`

```doom
export function writeRecord(fields: []String, out: &mut String): void
```

Append one record with a CRLF ending. Fields are quoted when needed.

## std/curve25519

Signatures and shared keys with public keys: Ed25519 from RFC 8032 and
X25519 from RFC 7748. `std/crypto` exports what programs need. The time of
functions with secrets does not depend on them.

### SigningKey

```doom
export struct SigningKey {}
```

A key that signs messages. Others check them with its public key.

- `function new(): Result<SigningKey, IoError>`  
  A new random key.
- `function fromSecret(secret: &[u8; 32]): SigningKey`  
  The key that belongs to 32 secret bytes, which must be random.
- `function secret(self: &SigningKey): [u8; 32]`  
  The bytes to keep secret, for `fromSecret`.
- `function publicKey(self: &SigningKey): [u8; 32]`  
  The bytes that others need for `checkSignature`.
- `function sign(self: &SigningKey, message: []u8): [u8; 64]`

```doom
export function checkSignature(publicKey: []u8, message: []u8, signature: []u8): bool
```

Whether the owner of a public key signed exactly this message.

### ExchangeKey

```doom
export struct ExchangeKey {}
```

A key with which two sides agree on a secret. Each side sends its public
key, and both get the same result from `agree`.

- `function new(): Result<ExchangeKey, IoError>`  
  A new random key.
- `function fromSecret(secret: &[u8; 32]): ExchangeKey`  
  The key that belongs to 32 secret bytes, which must be random.
- `function secret(self: &ExchangeKey): [u8; 32]`  
  The bytes to keep secret, for `fromSecret`.
- `function publicKey(self: &ExchangeKey): [u8; 32]`
- `function agree(self: &ExchangeKey, other: []u8): [u8; 32] | null`  
  The secret that both sides share, or null when the other public key is
  not a proper one. Do not use the result as a key: pass it to
  `deriveKey`, with both public keys as a part of the purpose. This does
  not tell who the other side is.

## std/debug

Text for values of any type, for debugging. Structs show their fields, and
containers show what they hold.

### Debug

Everything has a debug form, so no type has to declare this interface.

- `function debug(self: &Self, out: &mut String): void`

### `extend<T extends Integer> T implements Debug`

- `extend<T extends Integer> T implements Debug { function debug(self: &T, out: &mut String): void`

### `extend<T extends Float> T implements Debug`

- `extend<T extends Float> T implements Debug { function debug(self: &T, out: &mut String): void`

### `extend bool implements Debug`

- `extend bool implements Debug { function debug(self: &bool, out: &mut String): void`

### `extend str implements Debug`

- `function debug(self: &str, out: &mut String): void`

### `extend String implements Debug`

- `extend String implements Debug { function debug(self: &String, out: &mut String): void`

### `extend<T> []T implements Debug`

- `extend<T> []T implements Debug { function debug(self: &[]T, out: &mut String): void`

### `extend<T> Vector<T> implements Debug`

- `extend<T> Vector<T> implements Debug { function debug(self: &Vector<T>, out: &mut String): void`

### `extend<T> Deque<T> implements Debug`

- `function debug(self: &Deque<T>, out: &mut String): void`

### `extend<K, V> Map<K, V> implements Debug`

- `function debug(self: &Map<K, V>, out: &mut String): void`

### `extend<T> Set<T> implements Debug`

- `function debug(self: &Set<T>, out: &mut String): void`

### `extend<T> &T implements Debug`

- `extend<T> &T implements Debug { function debug(self: &(&T), out: &mut String): void`

### `extend<T> &mut T implements Debug`

- `extend<T> &mut T implements Debug { function debug(self: &(&mut T), out: &mut String): void`

### `extend<T> Option<T> implements Debug`

- `function debug(self: &Option<T>, out: &mut String): void`

### `extend<T> T implements Debug`

- `function debug(self: &T, out: &mut String): void`

```doom
export function inspect<T>(value: &T): String
```

Describe a value.

## std/deque

Queues with two ends.

### Deque

```doom
export struct Deque<T> implements Clone {
    readonly length: usize;
}
```

A queue with constant-time access to both ends, stored in a ring buffer.

- `function new(): Deque<T>`
- `function from(items: []T): Deque<T>`  
  Copy the elements of a slice.
- `function clone(self: &Deque<T>): Deque<T>`
- `function isEmpty(self: &Deque<T>): bool`
- `function pushBack(self: &mut Deque<T>, value: T): void`
- `function pushFront(self: &mut Deque<T>, value: T): void`
- `function popFront(self: &mut Deque<T>): T | null`
- `function popBack(self: &mut Deque<T>): T | null`
- `function at(self: &Deque<T>, index: usize): &T`  
  Count from the front.
- `function atMut(self: &mut Deque<T>, index: usize): &mut T`
- `function front(self: &Deque<T>): (&T) | null`
- `function back(self: &Deque<T>): (&T) | null`
- `function iterate(self: &Deque<T>): DequeIterator<T>`  
  The elements from the front to the back.
- `function intoIterator(self: Deque<T>): DequeElements<T>`  
  Consume the queue and yield its elements from the front to the back.
- `function clear(self: &mut Deque<T>): void`
- `function drop(self: &mut Deque<T>): void`

### DequeIterator

```doom
export struct DequeIterator<T> implements Iterator<&T> {}
```

- `function next(self: &mut DequeIterator<T>): (&T) | null`

### DequeElements

```doom
export struct DequeElements<T> implements Iterator<T> {}
```

- `function next(self: &mut DequeElements<T>): T | null`

### `extend<T extends Display> Deque<T> implements Display`

- `function format(self: &Deque<T>, out: &mut String): void`

## std/embed

Files that become part of the program while it is compiled, such as pages,
templates, and icons. The program needs none of them when it runs.

import { embedDirectory, embedText } from "std/embed";

const LICENSE = embedText("../LICENSE");

Paths are literals, and start at the directory of the source file that has
the call.

```doom
function embedText(path: str): str
```

The contents of a file with text.

```doom
function embedBytes(path: str): []u8
```

The contents of any file.

```doom
function embedDirectory(path: str): Vector<(str, []u8)>
```

All files below a directory with their paths, such as "images/logo.png", in
the order of these paths. Files and directories whose names start with a dot
are left out.

## std/fs

Files and directories. Paths are UTF-8 text, and every failure is an IoError.

### SeekFrom

```doom
export enum SeekFrom {
    Start,
    Current,
    End,
}
```

### File

```doom
export struct File implements Reader, Writer {
    readonly handle: i64;
}
```

An open file that closes on destruction.

- `function open(path: str): Result<File, IoError>`
- `function create(path: str): Result<File, IoError>`  
  Open for writing and discard existing contents.
- `function createNew(path: str): Result<File, IoError>`  
  Fail when the path already exists.
- `function createPrivate(path: str): Result<File, IoError>`  
  Like `createNew`, for a file that other users of the system cannot open,
  such as one with a key. On Windows, the directory decides about that.
- `function append(path: str): Result<File, IoError>`
- `function openReadWrite(path: str): Result<File, IoError>`
- `function read(self: &mut File, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes. Zero means end of file.
- `function write(self: &mut File, bytes: []u8): Result<void, IoError>`
- `function seek(self: &mut File, offset: i64, from: SeekFrom): Result<i64, IoError>`  
  Move the position and return its offset from the start.
- `function sync(self: &mut File): Result<void, IoError>`  
  Flush operating system buffers to storage.
- `function lock(self: &mut File): Result<void, IoError>`  
  Wait until no other open file holds a lock on this one, and lock it, for
  example so that a program runs only once. It ends with `unlock`, or when the
  file closes. Programs that do not ask for the lock can still use the file on
  Linux and macOS, but not on Windows.
- `function lockShared(self: &mut File): Result<void, IoError>`  
  Like `lock`, but several files can hold a shared lock at the same time.
- `function tryLock(self: &mut File): Result<bool, IoError>`  
  Like `lock`, but false at once when another file holds a lock.
- `function tryLockShared(self: &mut File): Result<bool, IoError>`
- `function unlock(self: &mut File): Result<void, IoError>`
- `function close(self: File): Result<void, IoError>`  
  Close and report errors that destruction would ignore.
- `function drop(self: &mut File): void`

```doom
export function readBytes(path: str): Result<Vector<u8>, IoError>
```

```doom
export function readText(path: str): Result<String, IoError>
```

Read a UTF-8 file. Malformed text reports InvalidData.

```doom
export function writeBytes(path: str, bytes: []u8): Result<void, IoError>
```

```doom
export function writeText(path: str, text: str): Result<void, IoError>
```

```doom
export function writeAtomic(path: str, bytes: []u8): Result<void, IoError>
```

Replace a file in one step so readers never see partial contents. The new
file has the permissions of the old one. When several threads or programs
replace a file at the same time, one of them is the last.

### FileKind

```doom
export enum FileKind {
    File,
    Directory,
    SymbolicLink,
    Other,
}
```

### Metadata

```doom
export struct Metadata {
    kind: FileKind;
    size: u64;
    modified: i64;
    mode: u32;
}
```

```doom
export function metadata(path: str): Result<Metadata, IoError>
```

```doom
export function linkMetadata(path: str): Result<Metadata, IoError>
```

Describe a symbolic link instead of its target.

```doom
export function exists(path: str): bool
```

```doom
export function isDirectory(path: str): bool
```

```doom
export function setMode(path: str, mode: u32): Result<void, IoError>
```

```doom
export function createDirectory(path: str): Result<void, IoError>
```

```doom
export function createDirectories(path: str): Result<void, IoError>
```

Create a directory and any missing parents.

```doom
export function removeFile(path: str): Result<void, IoError>
```

```doom
export function removeDirectory(path: str): Result<void, IoError>
```

```doom
export function removeTree(path: str): Result<void, IoError>
```

Remove a directory tree without following symbolic links, even when
somebody replaces a directory by a link in the meantime. Only Windows and
WASI have no protection against that.

```doom
export function rename(from: str, to: str): Result<void, IoError>
```

Replaces an existing file at the target.

```doom
export function hardLink(from: str, to: str): Result<void, IoError>
```

Give a file a second name on the same disk. Both are equal, and the contents
stay until the last name is removed.

```doom
export function symbolicLink(target: str, path: str): Result<void, IoError>
```

Create a symbolic link at a path. A relative target counts from the
directory of the link, and need not exist. Windows only allows this to
administrators and in developer mode, and otherwise the result is
`PermissionDenied`.

```doom
export function readLink(path: str): Result<String, IoError>
```

The target of a symbolic link, as it was written.

```doom
export function isSameFile(path: str, other: str): Result<bool, IoError>
```

Whether two paths lead to the same file or directory, also through links.

```doom
export function copyFile(from: str, to: str): Result<u64, IoError>
```

Copy file contents and return the number of bytes. `InvalidInput` when both
paths lead to the same file, which would be empty afterwards.

```doom
export function readDirectory(path: str): Result<Vector<String>, IoError>
```

Entry names in operating system order, without `.` and `..`. Names that are
not valid Unicode are left out.

### WalkEntry

```doom
export struct WalkEntry {
    path: String;
    kind: FileKind;
    depth: usize;
}
```

```doom
export function walkDirectory(path: str): Walk
```

Everything inside of a directory, sorted by name, with directories before
their contents. Symbolic links are listed, not followed. A directory that
cannot be read gives an error, and the walk goes on after it.

### Walk

```doom
export struct Walk implements Iterator<Result<WalkEntry, IoError>> {}
```

- `function skipContents(self: &mut Walk): void`  
  Leave out the contents of the directory that was returned last.
- `function next(self: &mut Walk): Result<WalkEntry, IoError> | null`

```doom
export function createTemporaryDirectory(prefix: str): Result<String, IoError>
```

Create an empty directory with a new name that only this user can open, in
the place for temporary files. Remove it with `removeTree`.

```doom
export function canonicalPath(path: str): Result<String, IoError>
```

Resolve symbolic links and relative parts of an existing path.

```doom
export function currentDirectory(): Result<String, IoError>
```

```doom
export function changeDirectory(path: str): Result<void, IoError>
```

## std/gpu

The graphics card that runs kernels.

A kernel is a function that is called once for every index below a count.
`kernel.dispatch(count, ...)` makes all calls. Threads start with them, and
a graphics card does the rest once that is faster, if OpenCL supports one.
The calls run at the same time and in any order, so two of them should only
change the same element through `Atomic`.

`DOOM_GPU=off` only uses threads, and `DOOM_GPU=require` stops the program
with the reason when a graphics card cannot run a kernel.

```doom
export function graphicsCard(): String | null
```

The name of the graphics card, or null when kernels run with threads.

## std/hash

Checksums and cryptographic digests.

```doom
export function crc32(bytes: []u8): u32
```

CRC-32 with the polynomial used by zip and png.

### Fingerprint

```doom
export struct Fingerprint implements Clone {}
```

A fast 128-bit hash that recognizes contents, such as files in a cache. It
offers no protection against data that somebody chose to collide, and the
result depends on the byte order of the machine.

- `function new(): Fingerprint`
- `function update(self: &mut Fingerprint, bytes: []u8): void`  
  Add a sequence of bytes. How they are divided into calls matters.
- `function finish(self: &Fingerprint): [u64; 2]`

### Sha256

```doom
export struct Sha256 implements Clone {}
```

Incremental SHA-256.

- `function new(): Sha256`
- `function digest(bytes: []u8): [u8; 32]`  
  The digest of one message.
- `function update(self: &mut Sha256, bytes: []u8): void`
- `function finish(self: Sha256): [u8; 32]`

### Sha512

```doom
export struct Sha512 implements Clone {}
```

- `function new(): Sha512`
- `function digest(bytes: []u8): [u8; 64]`  
  The digest of one message.
- `function update(self: &mut Sha512, bytes: []u8): void`
- `function finish(self: Sha512): [u8; 64]`

```doom
export function sha1(bytes: []u8): [u8; 20]
```

SHA-1, for old formats and protocols only: it is not secure.

## std/heap

A priority queue that returns its largest element first.

### Heap

```doom
export struct Heap<T> {
    readonly length: usize;
}
```

A priority queue that returns its largest element first.

- `function new(): Heap<T>`
- `function from(items: []T): Heap<T>`  
  Copy the elements of a slice.
- `function isEmpty(self: &Heap<T>): bool`
- `function peek(self: &Heap<T>): (&T) | null`
- `function push(self: &mut Heap<T>, value: T): void`
- `function pop(self: &mut Heap<T>): T | null`

### Reverse

```doom
export struct Reverse<T> implements Ordered {
    value: T;
}
```

Reverses the order of a value, which turns a Heap into a smallest-first
queue.

- `function compare(self: &Reverse<T>, other: &Reverse<T>): i32`

## std/hex

Hexadecimal text.

```doom
export function encode(bytes: []u8): String
```

```doom
export function decode(text: str): Vector<u8> | null
```

Returns null for an odd length or a character that is not a digit.

## std/http

Messages, a client, and a server for HTTP/1.1 and HTTP/2, with encryption
on the systems that `std/tls` supports.

```doom
export const BODY_LIMIT: usize = 67108864
```

```doom
export type BodyPart = Result<Vector<u8> | null, IoError>
```

The next part of a body, or null at its end.

### Headers

```doom
export struct Headers implements Clone {}
```

- `function new(): Headers`
- `function get(self: &Headers, name: str): str | null`  
  The first value of a header. Upper and lower case are the same.
- `function add(self: &mut Headers, name: str, value: str): void`  
  Add a header next to those with the same name.
- `function set(self: &mut Headers, name: str, value: str): void`  
  Replace all headers with a name by one.
- `function remove(self: &mut Headers, name: str): void`
- `function iterate(self: &Headers): HeaderIterator`  
  Iterate over names and values.
- `function isValid(self: &Headers): bool`  
  Whether names and values have no characters that could forge others.

### HeaderIterator

```doom
export struct HeaderIterator implements Iterator<(str, str)> {}
```

- `function next(self: &mut HeaderIterator): (str, str) | null`

### Request

```doom
export struct Request implements Clone {
    method: String;
    target: String;
    headers: Headers;
    body: Vector<u8>;
}
```

- `function new(method: str, target: str = ""): Request`  
  Without a target, clients take the path and query of the address that
  they send it to.
- `function stream(method: str, target: str, next: (move () => Future<BodyPart>) & ThreadSafe): Request`  
  A request whose body the client sends part by part, such as a large
  upload. The function gives one part after the other, and null at the
  end. Set the header "Content-Length" if you know it, because some
  servers need it.
  
  This always uses HTTP/1.1. The body can be sent only once, so a redirect
  that needs it again is the result. `fileRequest` in `std/web` sends a file.
- `function isStream(self: &Request): bool`  
  Whether the body comes from `stream`, so that `body` does not have it.
- `function path(self: &Request): str`  
  The target without its query.
- `function query(self: &Request, name: str): String | null`  
  The decoded value of a parameter in the query.
- `function setJson<T extends ToJson>(self: &mut Request, value: &T): void`  
  Set the body to the JSON of a value.
- `function decode<T extends FromJson>(self: &Request): Result<T, String>`  
  Read the body as JSON of a type.
- `function asText(self: &Request): String | null`  
  The body as text, or null when it is not valid UTF-8.
- `function encode(self: &Request): Result<Vector<u8>, IoError>`

### Response

```doom
export struct Response implements Clone {
    status: u16;
    headers: Headers;
    body: Vector<u8>;
}
```

- `function new(status: u16): Response`
- `function text(status: u16, content: str): Response`
- `function html(status: u16, content: str): Response`  
  A page. Use `escapeHtml` of `std/web` for text from somewhere else.
- `function stream(status: u16, next: (move () => Future<BodyPart>) & ThreadSafe): Response`  
  A response whose body the server sends part by part, such as a long
  download or events that happen later. The function gives one part after
  the other, and null at the end. After an error, the client notices that
  the rest is missing. Set the header "Content-Length" if you know it.
- `function upgrade(run: (move once (Upgraded) => Future<void>) & ThreadSafe): Response`  
  Leave HTTP and give the connection to a function, as WebSockets do. The
  response has the status 101, and its headers "Upgrade" and "Connection"
  tell the client what comes next. Servers refuse this for HTTP/2.
  
  The function runs in place of the next request, and the connection
  closes when it ends, unless the function passes it on.
- `function isStream(self: &Response): bool`  
  Whether the body comes from `stream`, so that `body` does not have it.
- `function json<T extends ToJson>(status: u16, value: &T): Response`  
  A response with the JSON of a value.
- `function decode<T extends FromJson>(self: &Response): Result<T, String>`  
  Read the body as JSON of a type.
- `function asText(self: &Response): String | null`  
  The body as text, or null when it is not valid UTF-8.
- `function encode(self: &Response): Result<Vector<u8>, IoError>`  
  The bytes of the response in HTTP/1.1. Fails for those from `stream`.

```doom
export function reason(status: u16): str
```

The usual phrase of a status code.

### Client

```doom
export struct Client {
    timeout: Duration;
    redirects: u32;
    bodyLimit: usize;
    headers: Headers;
    http2: bool;
    http2WithoutTls: bool;
    certificate: Vector<u8> | null;
}
```

Sends requests and keeps connections open for the next ones.

- `function new(): Client`
- `function get(self: &mut Client, url: str): Result<Response, IoError>`
- `function post(self: &mut Client, url: str, contentType: str, body: []u8): Result<Response, IoError>`
- `function postJson<T extends ToJson>(self: &mut Client, url: str, value: &T): Result<Response, IoError>`  
  Send a value as JSON.
- `function send(self: &mut Client, url: str, request: Request): Result<Response, IoError>`  
  Send a request and wait for the response. Bodies that the server
  compressed with gzip are restored.
- `function receive(self: &mut Client, url: str, request: Request, take: ([]u8) => Result<void, IoError>): Result<Response, IoError>`  
  Like `send`, but the body of a successful response goes to a function
  while it arrives, so it can be larger than the memory and `bodyLimit`.
  The response has it only if the status is not from 200 to 299:
  
  let file = File.create("data.zip")?;
  client.receive(url, Request.new("GET"), (bytes) => file.write(bytes))?;
  
  This always uses HTTP/1.1, and asks for bodies without compression.

### AsyncClient

```doom
export struct AsyncClient {
    timeout: Duration;
    redirects: u32;
    bodyLimit: usize;
    headers: Headers;
    http2: bool;
    http2WithoutTls: bool;
    connections: usize;
    certificate: Vector<u8> | null;
}
```

Sends requests from async functions, several at the same time:

const client = AsyncClient.new();
const responses = await all(urls.map((url) => client.get(url)));

Connections stay open for the next requests.

- `function new(): AsyncClient`
- `async function get(self: &AsyncClient, url: str): Result<Response, IoError>`
- `async function post(self: &AsyncClient, url: str, contentType: str, body: []u8): Result<Response, IoError>`
- `async function postJson<T extends ToJson>(self: &AsyncClient, url: str, value: &T): Result<Response, IoError>`  
  Send a value as JSON.
- `async function send(self: &AsyncClient, url: str, request: Request): Result<Response, IoError>`  
  Send a request and wait for the response. Bodies that the server
  compressed with gzip are restored.
- `async function download(self: &AsyncClient, url: str, request: Request): Result<Download, IoError>`  
  Send a request, and get the response as soon as its headers are there.
  `next` of the result gives the body while it arrives, so it can be
  larger than the memory and `bodyLimit`:
  
  let download = await client.download(url, Request.new("GET"))?;
  while (await download.next()? is Some(bytes)) { file.write(&bytes)?; }
  
  This always uses HTTP/1.1, and asks for bodies without compression.
- `async function upgrade(self: &AsyncClient, url: str, request: Request): Result<(Response, Upgraded | null), IoError>`  
  Send a request that asks to leave HTTP, as WebSockets do, over a
  connection of its own. If the server agrees with the status 101, the
  connection comes with its response. Does not follow redirects.
- `function drop(self: &mut AsyncClient): void`

### Download

```doom
export struct Download {
    readonly response: Response;
}
```

A response whose body arrives part by part. Its end closes the connection if
something of the body is missing.

- `async function next(self: &mut Download): BodyPart`  
  The next bytes of the body, or null at its end.

```doom
export function send(url: str, request: Request): Result<Response, IoError>
```

Send one request to the server of a URL. A `Client` is faster for several.

```doom
export function get(url: str): Result<Response, IoError>
```

```doom
export function post(url: str, contentType: str, body: []u8): Result<Response, IoError>
```

### ServerOptions

```doom
export struct ServerOptions implements Clone {
    bodyLimit: usize;
    timeout: Duration;
    stopsOnInterrupt: bool;
    tls: TlsServer | null;
}
```

- `function new(): ServerOptions`

### Handler

```doom
export enum Handler {
    Plain(run: move (Request) => Response),
    Waiting(run: move (Request) => Future<Response>),
}
```

### Answer

What the function of a server can return: a response, or one that comes
later.

- `function handler(handle: move (Request) => Self): Handler`

### `extend Response implements Answer`

- `function handler(handle: move (Request) => Response): Handler`

### `extend Future<Response> implements Answer`

- `function handler(handle: move (Request) => Future<Response>): Handler`

```doom
export function serve<R extends Answer>(listener: AsyncListener, handle: move (Request) => R, options: ServerOptions = ServerOptions.new()): Future<Result<void, IoError>>
```

Answer requests until accepting connections fails. Every connection has its
own task, and `handle` runs on the thread of the executor.

An async `handle` can wait for something while other requests are answered.
Several threads can serve one address, each with its own executor and a
`share` of the listener.

```doom
export function serveAsync(listener: AsyncListener, options: ServerOptions, handle: move (Request) => Future<Response>): Future<Result<void, IoError>>
```

The same as `serve` with a function that waits, from before `serve` took one.

### Upgraded

```doom
export struct Upgraded {}
```

A connection that no longer speaks HTTP, from `Response.upgrade` or
`AsyncClient.upgrade`.

- `async function read(self: &mut Upgraded, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes. Zero means that the peer finished sending.
- `async function write(self: &mut Upgraded, bytes: []u8, limit: Duration): Result<void, IoError>`  
  Write every byte. The limit is for each part of long data.
- `function tryRead(self: &mut Upgraded, limit: usize, out: &mut Vector<u8>, context: &mut FutureContext): Result<usize, IoError> | null`  
  Like `read`, for futures that do several things at once. Null when
  nothing arrived yet, and then the context knows what to wait for.
- `function tryWrite(self: &mut Upgraded, bytes: []u8, context: &mut FutureContext): Result<usize, IoError> | null`  
  Write what fits, or give null and tell the context what to wait for.

## std/http2

The frames and headers of HTTP/2, from RFC 9113 and RFC 7541.

This module only turns bytes into messages and messages into bytes. The
client and the server in `std/http` move the bytes, and speak both versions.

```doom
export const PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
```

### Http2Event

```doom
export enum Http2Event {
    Message(stream: u32, headers: Headers, body: Vector<u8>),
    TooLarge(stream: u32),
    Reset(stream: u32, code: u32),
}
```

What a connection received.

### Http2

```doom
export struct Http2 {
    input: Vector<u8>;
    output: Vector<u8>;
    readonly isOver: bool;
    readonly isLeaving: bool;
}
```

One connection. Put received bytes into `input`, call `next` until it
returns null, and send what `fill` puts into `output`.

- `function server(bodyLimit: usize): Http2`
- `function client(bodyLimit: usize): Http2`
- `function leave(self: &mut Http2): void`  
  Tell the other side to use another connection for new requests.
- `function isBusy(self: &Http2): bool`  
  Whether messages are on their way in either direction.
- `function hasRoom(self: &Http2): bool`  
  Whether a request can start now.
- `function cancel(self: &mut Http2, stream: u32): void`  
  Give up on a stream.
- `function next(self: &mut Http2): Http2Event | null`  
  The next complete message, or null when more bytes are needed.
- `function request(self: &mut Http2, method: str, scheme: str, authority: str, target: str, headers: &Headers, body: Vector<u8>): u32 | null`  
  Send a request and return its stream. Needs `hasRoom`. Returns null for
  headers that cannot be sent.
- `function respond(self: &mut Http2, stream: u32, status: u16, headers: &Headers, body: Vector<u8>): bool`  
  Answer a request. Returns false for headers that cannot be sent. The
  stream may be gone already, which is no error.
- `function begin(self: &mut Http2, stream: u32, status: u16, headers: &Headers): bool`  
  Like `respond`, but the body follows in parts from `append`, until `end`.
- `function waiting(self: &Http2, stream: u32): usize | null`  
  How many bytes of a body wait for the other side to have room, or null
  when the stream is gone.
- `function append(self: &mut Http2, stream: u32, bytes: []u8): void`  
  Add a part to the body of a stream. Does nothing when it is gone.
- `function end(self: &mut Http2, stream: u32): void`  
  The body of a stream is complete.
- `function fill(self: &mut Http2, limit: usize): void`  
  Put bodies into `output`, up to about `limit` bytes. The streams take
  turns, and wait when the other side has no room.

## std/io

Standard input and output, and buffers for files and sockets.

```doom
export function writeAll(file: i64, bytes: []u8): Result<void, IoError>
```

Write every byte to an open file descriptor.

```doom
export function readSome(file: i64, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>
```

Append up to `limit` bytes and return the count. Zero means end of input.

```doom
export function print<T extends Display>(value: &T): void
```

Standard output helpers ignore write errors, such as a closed pipe.

```doom
export function println<T extends Display>(value: &T): void
```

```doom
export function printError<T extends Display>(value: &T): void
```

```doom
export function readLine(): Result<String | null, IoError>
```

Read one line without its ending. Returns null at the end of input.

```doom
export function readInput(): Result<Vector<u8>, IoError>
```

Read everything from standard input.

```doom
export function isTerminal(file: i64): bool
```

Whether an open file descriptor is a terminal.

### Reader

Something that bytes come from, such as a file, a connection, or the output of
a program.

- `function read(self: &mut Self, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes and return the count. Zero means the end.
- `function readToEnd(self: &mut Self, out: &mut Vector<u8>): Result<void, IoError>`  
  Append everything until the end.

### Writer

Something that takes bytes, such as a file, a connection, or the input of a
program.

- `function write(self: &mut Self, bytes: []u8): Result<void, IoError>`  
  Write every byte.
- `function writeText(self: &mut Self, text: str): Result<void, IoError>`

### BufferedReader

```doom
export struct BufferedReader<R extends Reader> {}
```

Reads from a source in large pieces and gives lines or exact counts of bytes.
Files of any size fit, because it only keeps the current piece:
`for (const line of BufferedReader.new(File.open(path)?)) { ... }`. Each line is
a `Result`.

- `function new(source: R): BufferedReader<R>`
- `function withLimit(source: R, limit: usize): BufferedReader<R>`  
  A longer line is an `InvalidData` error. Use this for senders that you do not
  trust, who could fill the memory with a line that never ends.
- `function inner(self: &mut BufferedReader<R>): &mut R`  
  What it reads from, for example to answer on the same connection. Bytes that
  are in the buffer are no longer there.
- `function readLine(self: &mut BufferedReader<R>): Result<String | null, IoError>`  
  The next line without its ending, or null at the end.
- `function readExactly(self: &mut BufferedReader<R>, count: usize): Result<Vector<u8> | null, IoError>`  
  Exactly `count` bytes, or null at the end. An end in the middle of them is an
  `InvalidData` error.

### `extend<R extends Reader> BufferedReader<R> implements Reader`

- `function read(self: &mut BufferedReader<R>, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`

### `extend<R extends Reader> BufferedReader<R> implements Iterator<Result<String, IoError>>`

- `function next(self: &mut BufferedReader<R>): Result<String, IoError> | null`

### LineReader

```doom
export struct LineReader {}
```

Reads lines from an open file descriptor in large pieces. Use only one reader for
a file.

- `function new(file: i64): LineReader`
- `function stdin(): LineReader`
- `function read(self: &mut LineReader): Result<String | null, IoError>`  
  The next line without its ending, or null at the end.

### BufferedWriter

```doom
export struct BufferedWriter {}
```

Collects output and writes it in large pieces.

- `function new(file: i64): BufferedWriter`
- `function stdout(): BufferedWriter`
- `function write(self: &mut BufferedWriter, text: str): Result<void, IoError>`
- `function flush(self: &mut BufferedWriter): Result<void, IoError>`
- `function drop(self: &mut BufferedWriter): void`

## std/json

JSON from RFC 8259.

### Json

```doom
export enum Json implements Clone, Display, Equal {
    Null,
    Bool(value: bool),
    Int(value: i64),
    Number(value: f64),
    Text(value: String),
    Array(items: Vector<Json>),
    Object(fields: Map<String, Json>),
}
```

A JSON document. Integers keep full 64-bit precision, and objects keep
the order of their keys.

- `function object(): Json`
- `function array(): Json`
- `function from(text: str): Json`
- `function parse(text: str): Result<Json, JsonError>`
- `function get(self: &Json, key: str): (&Json) | null`  
  Look up an object field.
- `function at(self: &Json, index: usize): &Json`
- `function set(self: &mut Json, key: str, value: Json): void`  
  Set a field of an object.
- `function push(self: &mut Json, value: Json): void`  
  Append to an array.
- `function count(self: &Json): usize`  
  Number of array items or object fields.
- `function asText(self: &Json): str | null`
- `function asInt(self: &Json): i64 | null`
- `function asNumber(self: &Json): f64 | null`
- `function asBool(self: &Json): bool | null`
- `function asArray(self: &Json): []Json`
- `function format(self: &Json, out: &mut String): void`  
  Compact text.
- `function pretty(self: &Json, indent: usize): String`  
  Text with one item per line.
- `function equals(self: &Json, other: &Json): bool`  
  Objects are equal regardless of the order of their fields.

```doom
export function writeJsonText(text: str, out: &mut String): void
```

Append a quoted JSON string.

### JsonError

```doom
export struct JsonError implements Display {
    message: str;
    offset: usize;
}
```

- `function format(self: &JsonError, out: &mut String): void`

### ToJson

Converts values to JSON. Types that declare the interface without a method
become objects with their public fields. An enum becomes the name of its
variant, or an object from that name to the payload.

- `function toJson(self: &Self): Json`

### `extend<T extends Integer> T implements ToJson`

- `function toJson(self: &T): Json`  
  Numbers beyond 64-bit signed integers lose precision.

### `extend f64 implements ToJson`

- `extend f64 implements ToJson { function toJson(self: &f64): Json`

### `extend f32 implements ToJson`

- `extend f32 implements ToJson { function toJson(self: &f32): Json`

### `extend bool implements ToJson`

- `extend bool implements ToJson { function toJson(self: &bool): Json`

### `extend str implements ToJson`

- `extend str implements ToJson { function toJson(self: &str): Json`

### `extend String implements ToJson`

- `extend String implements ToJson { function toJson(self: &String): Json`

### `extend Json implements ToJson`

- `extend Json implements ToJson { function toJson(self: &Json): Json`

### `extend<T extends ToJson> []T implements ToJson`

- `function toJson(self: &[]T): Json`

### `extend<T extends ToJson> Vector<T> implements ToJson`

- `function toJson(self: &Vector<T>): Json`

### `extend<T extends ToJson> Option<T> implements ToJson`

- `function toJson(self: &Option<T>): Json`

### `extend<V extends ToJson> Map<String, V> implements ToJson`

- `function toJson(self: &Map<String, V>): Json`

### FromJson

Reads values from JSON. A struct that declares the interface without a
method takes the fields of an object with the names of its own, and an enum
takes what `ToJson` writes. Fields that are not known are ignored, and
missing ones are only fine for optional values.

const user = parseJson<User>(text)?;

- `function fromJson(value: &Json): Result<Self, String>`

```doom
export function parseJson<T extends FromJson>(text: str): Result<T, String>
```

Read a value from JSON text. Errors say what is wrong and where.

### `extend Json`

- `function decode<T extends FromJson>(self: &Json): Result<T, String>`  
  Read a value of another type. Errors name the place, such as
  `users[2].age: expected a whole number, found "x"`.
- `function field<T extends FromJson>(self: &Json, name: str): Result<T, String>`  
  Read a field of an object.
- `function variant(self: &Json): Result<(str, &Json), String>`  
  The name of a variant of an enum and the object with its payload.
- `function unknownVariant(self: &Json, name: str): String`
- `function expected(self: &Json, what: str): String`  
  An error that says what a value should have been.

### `extend<T extends Integer> T implements FromJson`

- `function fromJson(value: &Json): Result<T, String>`

### `extend f64 implements FromJson`

- `function fromJson(value: &Json): Result<f64, String>`

### `extend f32 implements FromJson`

- `function fromJson(value: &Json): Result<f32, String>`

### `extend bool implements FromJson`

- `function fromJson(value: &Json): Result<bool, String>`

### `extend String implements FromJson`

- `function fromJson(value: &Json): Result<String, String>`

### `extend Json implements FromJson`

- `function fromJson(value: &Json): Result<Json, String>`

### `extend<T extends FromJson> Vector<T> implements FromJson`

- `function fromJson(value: &Json): Result<Vector<T>, String>`

### `extend<T extends FromJson> Option<T> implements FromJson`

- `function fromJson(value: &Json): Result<T | null, String>`

### `extend<V extends FromJson> Map<String, V> implements FromJson`

- `function fromJson(value: &Json): Result<Map<String, V>, String>`

## std/library

Shared libraries that a program opens while it runs, such as plugins, or
libraries of the system that may be missing.

const library = Library.open("libm.so.6")?;
const cosine = unsafe { library.symbol<extern "C" (f64) => f64>("cos") };
if (cosine is Some(call)) { println(unsafe { call(0.0) }); }

`doom build --emit shared` creates such libraries. WebAssembly has none, and
programs for Linux that are linked statically cannot open any.

### Library

```doom
export struct Library {}
```

A library that closes on destruction.

- `function open(path: str): Result<Library, IoError>`  
  Open the library at a path. A name without a directory is looked up where
  the system keeps its libraries.
- `unsafe function symbol<T>(self: &Library, name: str): T | null`  
  A function or variable with its C name, or null when the library has none.
  `T` is a C function pointer such as `extern "C" (i32) => i32`, or a raw
  pointer. Nothing checks that it is the right one, and it must not be used
  after the library was closed.
- `function drop(self: &mut Library): void`

## std/log

Log lines with a level, the time, and named values.

const log = Logger.new(Level.Info).with("server", "a1");
log.info("listening");
log.with("port", 8080).warn("no certificate");

Loggers are ordinary values: pass them to the code that needs one. Threads
can share a logger, and lines do not mix.

### Level

```doom
export enum Level {
    Debug,
    Info,
    Warn,
    Error,
    Off,
}
```

### Logger

```doom
export struct Logger implements Clone {
    level: Level;
    json: bool;
}
```

- `function new(level: Level): Logger`  
  Write to standard error everything from a level on.
- `function to(file: i64, level: Level): Logger`  
  Write to an open file.
- `function levelNamed(name: str): Level | null`  
  The level with a name such as `info`, for settings.
- `function with<T extends Display>(self: &Logger, name: str, value: T): Logger`  
  A logger that adds a named value to its lines.
- `function enabled(self: &Logger, level: Level): bool`  
  Whether lines of a level are written, to skip expensive messages.
- `function debug<T extends Display>(self: &Logger, message: T): void`
- `function info<T extends Display>(self: &Logger, message: T): void`
- `function warn<T extends Display>(self: &Logger, message: T): void`
- `function error<T extends Display>(self: &Logger, message: T): void`
- `function line(self: &Logger, level: Level, message: str, time: &DateTime): String`  
  The line that a message becomes.

## std/map

Hash maps that keep the order of insertion.

### Map

```doom
export struct Map<K, V> implements Clone {
    readonly length: usize;
}
```

A hash map that iterates in insertion order.

Lookups accept any type that can be compared with the key and hashes the
same way, so a `Map<String, T>` can be searched with a `str`.

- `function new(): Map<K, V>`
- `function from(entries: [](K, V)): Map<K, V>`  
  A map with copies of some entries, of which the last one counts for each
  key: `Map.from([("a", 1), ("b", 2)])`.
- `function isEmpty(self: &Map<K, V>): bool`
- `function set(self: &mut Map<K, V>, key: K, value: V): V | null`  
  Insert or overwrite a value and return the one it replaced, also written
  as `map[key] = value;`.
- `function getOrSet(self: &mut Map<K, V>, key: K, value: V): &mut V`  
  The value of a key, after inserting the given one if there is none.
  
  *counts.getOrSet(word, 0) += 1;
- `function get<Q = K>(self: &Map<K, V>, key: Q): (&V) | null`
- `function getMut<Q = K>(self: &mut Map<K, V>, key: Q): (&mut V) | null`
- `function at<Q = K>(self: &Map<K, V>, key: Q): &V`  
  The value of a key that has to be there, also written as `map[key]`.
- `function atMut<Q = K>(self: &mut Map<K, V>, key: Q): &mut V`
- `function has<Q = K>(self: &Map<K, V>, key: Q): bool`
- `function remove<Q = K>(self: &mut Map<K, V>, key: Q): V | null`
- `function retain(self: &mut Map<K, V>, keep: (&K, &mut V) => bool): void`  
  Remove the entries for which the function returns false.
- `function clear(self: &mut Map<K, V>): void`
- `function iterate(self: &Map<K, V>): MapIterator<K, V>`  
  Iterate over (key, value) reference pairs in insertion order.
- `function intoIterator(self: Map<K, V>): MapEntries<K, V>`  
  Consume the map and yield its keys and values in insertion order.
- `function keys(self: &Map<K, V>): MapKeys<K, V>`
- `function values(self: &Map<K, V>): MapValues<K, V>`

### `extend<K, V extends Equal> Map<K, V> implements Equal`

- `function equals(self: &Map<K, V>, other: &Map<K, V>): bool`

### `extend<K extends Display, V extends Display> Map<K, V> implements Display`

- `function format(self: &Map<K, V>, out: &mut String): void`

### MapIterator

```doom
export struct MapIterator<K, V> implements Iterator<(&K, &V)> {}
```

- `function next(self: &mut MapIterator<K, V>): (&K, &V) | null`

### MapEntries

```doom
export struct MapEntries<K, V> implements Iterator<(K, V)> {}
```

- `function next(self: &mut MapEntries<K, V>): (K, V) | null`

### MapKeys

```doom
export struct MapKeys<K, V> implements Iterator<&K> {}
```

- `function next(self: &mut MapKeys<K, V>): (&K) | null`

### MapValues

```doom
export struct MapValues<K, V> implements Iterator<&V> {}
```

- `function next(self: &mut MapValues<K, V>): (&V) | null`

## std/math

Mathematical constants and helpers. Functions such as `sqrt` and `sin`
are methods of f64.

```doom
export const PI = 3.141592653589793
```

```doom
export const TAU = 6.283185307179586
```

```doom
export const E = 2.718281828459045
```

```doom
export const SQRT2 = 1.4142135623730951
```

```doom
export const LN2 = 0.6931471805599453
```

```doom
export const LN10 = 2.302585092994046
```

```doom
export function infinity(): f64
```

```doom
export function notANumber(): f64
```

```doom
export function floatFromBits(bits: u64): f64
```

```doom
export function radians(degrees: f64): f64
```

```doom
export function degrees(radians: f64): f64
```

```doom
export function gcd<T extends Integer>(left: T, right: T): T
```

Greatest common divisor.

```doom
export function lcm<T extends Integer>(left: T, right: T): T
```

Least common multiple.

```doom
export function integerSqrt(value: u64): u64
```

Largest integer whose square is at most a value.

## std/memory

Typed allocation and moves through raw pointers.

```doom
export function tryAllocate<T>(count: usize): (*mut T) | null
```

Allocate uninitialized storage or return null when memory runs out.
Zero-sized requests return a well-aligned pointer that must not be read.

```doom
export function allocate<T>(count: usize): *mut T
```

```doom
export unsafe function reallocate<T>(place: *mut T, oldCount: usize, count: usize): *mut T
```

Resize storage from `allocate` and move its elements.

```doom
export unsafe function grow<T>(place: *mut T, capacity: usize, needed: usize): (*mut T, usize)
```

Make room for a growing list, at least twice as much as before, so that
adding many elements one by one stays fast. Returns the storage and how many
elements fit. It knows nothing about the list, which can stay in registers.

```doom
export unsafe function release<T>(place: *mut T, count: usize): void
```

The count must match the allocation. Elements are not destroyed.

```doom
export unsafe function moveElements<T>(to: *mut T, from: *const T, count: usize): void
```

Move possibly overlapping elements without destroying the destination.

```doom
export function replace<T>(place: &mut T, value: T): T
```

Store a new value and return the old one.

```doom
export function swap<T>(left: &mut T, right: &mut T): void
```

```doom
export function drop<T>(value: T): void
```

Destroy a value before the end of its scope.

## std/net

Connections over TCP and between programs on one computer, and datagrams.
Names resolve to IPv4 and IPv6 addresses.

### TcpStream

```doom
export struct TcpStream implements Reader, Writer {
    readonly handle: i64;
}
```

A connection that closes on destruction.

- `function connect(host: str, port: u16): Result<TcpStream, IoError>`
- `function connectWithin(host: str, port: u16, limit: Duration): Result<TcpStream, IoError>`  
  Connect within a time, which does not include looking up the name. If
  it has several addresses, the first one that answers wins.
- `function connectLocal(path: str): Result<TcpStream, IoError>`  
  Connect to a program on the same computer that listens at a path, which
  Unix calls a domain socket.
- `function read(self: &mut TcpStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes. Zero means that the peer finished sending.
- `function write(self: &mut TcpStream, bytes: []u8): Result<void, IoError>`  
  Write every byte.
- `function finish(self: &mut TcpStream): Result<void, IoError>`  
  Tell the peer that no more data follows.
- `function setTimeout(self: &mut TcpStream, limit: Duration): Result<void, IoError>`  
  Limit how long reads and writes wait. Zero waits forever.
- `function setBlocking(self: &mut TcpStream, blocking: bool): Result<void, IoError>`  
  Without blocking, operations that would wait fail with `WouldBlock`.
- `function writeSome(self: &mut TcpStream, bytes: []u8): Result<usize, IoError>`  
  Write what fits without waiting, and return the number of bytes.
- `function drop(self: &mut TcpStream): void`

### TcpListener

```doom
export struct TcpListener {
    readonly handle: i64;
}
```

- `function bind(host: str, port: u16): Result<TcpListener, IoError>`  
  Port zero picks a free port.
- `function bindLocal(path: str): Result<TcpListener, IoError>`  
  Listen at a path of the file system, for programs on the same computer.
  The rights of the directory decide who can connect. Paths can have about
  100 bytes. The file stays after the end, and the next listener replaces
  it, except on Windows, where the program has to remove it.
- `function port(self: &TcpListener): Result<u16, IoError>`  
  Fails with `Unsupported` for a listener at a path.
- `function accept(self: &TcpListener): Result<TcpStream, IoError>`  
  Wait for the next connection.
- `function setBlocking(self: &TcpListener, blocking: bool): Result<void, IoError>`  
  Without blocking, `accept` fails with `WouldBlock` instead of waiting.
- `function drop(self: &mut TcpListener): void`

### Address

```doom
export struct Address {}
```

The sender or receiver of a datagram.

- `function equals(self: &Address, other: &Address): bool`

### Packet

```doom
export struct Packet {
    bytes: Vector<u8>;
    from: Address;
}
```

A datagram that arrived.

### UdpSocket

```doom
export struct UdpSocket {
    readonly handle: i64;
}
```

Sends and receives datagrams.

- `function bind(host: str, port: u16): Result<UdpSocket, IoError>`  
  Port zero picks a free port.
- `function port(self: &UdpSocket): Result<u16, IoError>`
- `function resolve(self: &UdpSocket, host: str, port: u16): Result<Address, IoError>`  
  Look up an address that this socket can send to.
- `function send(self: &UdpSocket, bytes: []u8, to: &Address): Result<void, IoError>`
- `function receive(self: &UdpSocket): Result<Packet, IoError>`  
  Wait for the next datagram.
- `function setTimeout(self: &UdpSocket, limit: Duration): Result<void, IoError>`  
  Limit how long `receive` waits. Zero waits forever.
- `function drop(self: &mut UdpSocket): void`

### Interest

```doom
export struct Interest {
    handle: i64;
    read: bool;
    write: bool;
}
```

```doom
export function poll(items: []mut Interest, limit: Duration): Result<usize, IoError>
```

Wait until a socket is ready, and leave the kinds of access that are ready
in `items`. Returns the number of ready sockets, or zero after the limit.

## std/os

Portable operating system status codes shared by the I/O modules.

### IoError

```doom
export enum IoError implements Display {
    Other = 1,
    NotFound = 2,
    PermissionDenied = 3,
    AlreadyExists = 4,
    InvalidInput = 5,
    IsDirectory = 6,
    NotDirectory = 7,
    DirectoryNotEmpty = 8,
    NoSpace = 9,
    Interrupted = 10,
    BrokenPipe = 11,
    ConnectionRefused = 12,
    ConnectionReset = 13,
    TimedOut = 14,
    Unsupported = 15,
    AddressUnavailable = 16,
    WouldBlock = 17,
    InvalidData = 18,
    Untrusted = 19,
}
```

Values match the status table in runtime/doom_rt.c.

- `function message(self: IoError): str`
- `function format(self: &IoError, out: &mut String): void`

```doom
export function checkStatus(status: i64): Result<i64, IoError>
```

Turn a runtime result into its nonnegative value or an error.

### System

```doom
export enum System {
    Other,
    Linux,
    MacOs,
    Windows,
    Wasi,
}
```

### Processor

```doom
export enum Processor {
    Other,
    X86_64,
    Arm64,
    Wasm32,
    RiscV64,
}
```

```doom
export function system(): System
```

The system this program was built for.

```doom
export function processor(): Processor
```

## std/password

Storing passwords, and keys from passwords with scrypt from RFC 7914.
`std/crypto` exports what programs need.

```doom
export function scrypt(password: []u8, salt: []u8, logarithm: u32, blockSize: u32, rounds: u32, out: []mut u8): void
```

Fill a key from a password with scrypt. The work takes
`128 * blockSize << logarithm` bytes of memory, which makes guessing
expensive, and repeats `rounds` times. To store passwords, use
`hashPassword`.

```doom
export function hashPassword(password: str): Result<String, IoError>
```

Text to store instead of a password, for `checkPassword`. It contains a
random salt and the limits of scrypt, which are 32 MiB of memory and three
rounds now, so that they can grow later.

```doom
export function checkPassword(password: str, stored: str): bool
```

Whether a password belongs to a text from `hashPassword`. False when the
text is something else.

## std/path

Textual path handling with `/` separators. Windows accepts them too, and
drive prefixes such as `C:` count as part of the root.

```doom
export function isAbsolute(path: str): bool
```

```doom
export function join(base: str, path: str): String
```

Append a relative path. An absolute second path replaces the first.

```doom
export function directory(path: str): str
```

The path without its last part: "a/b.txt" to "a", and "a" to "".

```doom
export function fileName(path: str): str
```

The last part: "a/b.txt" to "b.txt".

```doom
export function extension(path: str): str
```

The extension without its dot: "b.tar.gz" to "gz". Names that start with
their only dot have none.

```doom
export function stem(path: str): str
```

The file name without its extension.

```doom
export function normalize(path: str): String
```

Resolve `.`, `..`, and repeated separators without reading the disk.

```doom
export function relative(from: str, to: str): String
```

The path that leads from a directory to a target. Both must be absolute or
both relative to the same place.

## std/process

Other programs, and the arguments and environment of this one.

```doom
export function args(): Vector<String>
```

Command-line arguments without the program name.

```doom
export function programName(): String
```

The path used to start this program.

```doom
export function executablePath(): Result<String, IoError>
```

Absolute path of the running program.

```doom
export function environment(name: str): String | null
```

```doom
export function exit(status: i32): never
```

Stop immediately. Values in scope are not destroyed.

```doom
export function id(): i64
```

```doom
export function catchInterrupts(): void
```

Let the program finish its work when someone asks it to stop, with Ctrl-C or
from the system. After this call `interrupted` tells about the first
request, and a second one ends the program at once.

```doom
export function interrupted(): bool
```

Whether the program should stop. Needs `catchInterrupts`.

### Stream

```doom
export enum Stream {
    Inherit,
    Discard,
    Pipe,
}
```

### Output

```doom
export struct Output {
    status: i32;
    stdout: Vector<u8>;
}
```

### Capture

```doom
export struct Capture {
    status: i32 | null;
    stdout: Vector<u8>;
    stderr: Vector<u8>;
}
```

Everything a program left behind.

### Command

```doom
export struct Command {}
```

Describes a program to start. Arguments are passed without a shell.

A name without a directory is looked up in PATH. The current directory does
not count, not even on Windows. Windows runs batch files (`.bat` and `.cmd`) with `cmd`. They get
their arguments quoted for it, and `spawn` fails with `InvalidInput` if one
contains a line break.

- `function new(program: str): Command`
- `function arg(self: &mut Command, value: str): void`
- `function rawArg(self: &mut Command, text: str): void`  
  Add text to the command line of Windows as it is, for programs that do
  not follow the usual rules for quotes:
  
  command.arg("/d"); command.arg("/s"); command.arg("/c");
  command.rawArg("\"echo \"a b\"\"");
  
  Never put text from others into it. Programs of other systems get a
  list of arguments, so there `spawn` fails with `Unsupported`.
- `function workingDirectory(self: &mut Command, path: str): void`
- `function variable(self: &mut Command, name: str, value: str): void`  
  Set an environment variable for the program.
- `function stdin(self: &mut Command, stream: Stream): void`
- `function stdout(self: &mut Command, stream: Stream): void`
- `function stderr(self: &mut Command, stream: Stream): void`
- `function spawn(self: &Command): Result<Child, IoError>`  
  Fails with `InvalidInput` when a text contains a zero, because other
  programs would only see what comes before it.
- `function run(self: &Command): Result<i32, IoError>`  
  Run to completion and return the exit status.
- `function output(self: &mut Command): Result<Output, IoError>`  
  Run to completion and collect standard output.

### `extend Command`

- `function capture(self: &mut Command, input: []u8 | null, limit: Duration): Result<Capture, IoError>`  
  Collect both outputs, and stop the program when it takes longer than
  the limit. The programs that it started keep running, and what they
  write after that is not collected. Without an input the program reads that of the caller.

### Child

```doom
export struct Child implements Reader, Writer {
    readonly process: i64;
}
```

A running program. Destruction closes its pipes and does not stop it.

- `function write(self: &mut Child, bytes: []u8): Result<void, IoError>`  
  Write to a piped standard input.
- `function read(self: &mut Child, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append from a piped standard output. Zero means end of output.
- `function readError(self: &mut Child, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append from a piped standard error. Zero means end of output.
- `function closeInput(self: &mut Child): void`
- `function wait(self: &mut Child): Result<i32, IoError>`  
  Close standard input and wait. Signals report 128 plus their number.
- `function waitFor(self: &mut Child, limit: Duration): Result<i32 | null, IoError>`  
  Wait for a limited time and return null when the program still runs.
- `function stop(self: &mut Child): Result<void, IoError>`  
  Ask the process to finish. `InvalidInput` after its end was noticed.
  Unsupported on Windows, where only `kill`
  works.
- `function kill(self: &mut Child): Result<void, IoError>`
- `function drop(self: &mut Child): void`

## std/random

Random numbers. `Random` is fast and predictable. Use `secureBytes` for
keys and tokens.

```doom
export function secureBytes(out: []mut u8): Result<void, IoError>
```

Fill a slice from the operating system.

### Random

```doom
export struct Random {}
```

The xoshiro256** generator. Equal seeds give equal sequences.

- `function seeded(seed: u64): Random`
- `function new(): Random`  
  Seed from the operating system.
- `function next(self: &mut Random): u64`
- `function below(self: &mut Random, limit: u64): u64`  
  An unbiased number below a limit.
- `function range(self: &mut Random, low: i64, high: i64): i64`  
  From `low` up to, but not including, `high`.
- `function float(self: &mut Random): f64`  
  From 0 up to, but not including, 1.
- `function chance(self: &mut Random, probability: f64): bool`
- `function shuffle<T>(self: &mut Random, items: []mut T): void`
- `function choose<T>(self: &mut Random, items: []T): (&T) | null`

## std/reflect

Access to the structure of types. Everything is resolved at compile time.

```doom
function visitFields<T, V>(value: &T, visitor: &mut V): void
```

Call `visitor.field<F>(name: str, value: &F)` for every public field of
a struct, every element of a tuple, or the payload of the active variant
of an enum. The visitor's method is compiled for the type of each field.
An array is visited once as a slice without a name, and other types
have nothing to visit.

```doom
function variantName<T>(value: &T): str
```

Name of the active variant of an enum. Empty for other types.

## std/regex

Regular expressions.

The time to search grows with the length of the text times the length of
the pattern, whatever the pattern is, so patterns from others are safe.
Therefore there are no back references and no look-around.

Supported are `.`, `[a-z]`, `[^a-z]`, `\d \D \w \W \s \S`, `^ $ \b \B`,
groups `(a)`, `(?:a)`, and `(?<name>a)`, `a|b`, and the repetitions `* + ?
{2} {2,} {2,5}`, which take as little as possible with a `?` behind them.
`(?i)` at the start ignores the case of ASCII letters, `(?m)` lets `^` and
`$` match at line breaks, and `(?s)` lets `.` match line breaks.

### RegexError

```doom
export struct RegexError implements Display {
    offset: usize;
    message: str;
}
```

Where a pattern is wrong.

- `function format(self: &RegexError, out: &mut String): void`

### Match

```doom
export struct Match {}
```

A part of a text that a pattern matched.

- `function start(self: &Match): usize`
- `function end(self: &Match): usize`
- `function value(self: &Match): str`
- `function group(self: &Match, index: usize): str | null`  
  The text of a group, counted from 1 by opening parentheses. Null when
  the match did not need the group.

### Regex

```doom
export struct Regex {}
```

A compiled pattern. Threads can share it.

- `function parse(pattern: str): Result<Regex, RegexError>`
- `function escape(text: str): String`  
  Text that matches itself inside of a pattern.
- `function matches(self: &Regex, text: str): bool`  
  Whether the pattern matches somewhere in a text.
- `function find(self: &Regex, text: str): Match | null`  
  The first match.
- `function findFrom(self: &Regex, text: str, start: usize): Match | null`  
  The first match that begins at an offset or later.
- `function findAll(self: &Regex, text: str): Matches`  
  All matches that do not overlap.
- `function groupCount(self: &Regex): usize`  
  Number of groups, without the whole match.
- `function groupIndex(self: &Regex, name: str): usize | null`  
  Number of a named group, for `Match.group`.
- `function replaceAll(self: &Regex, text: str, replacement: str): String`  
  Replace every match. In the replacement, `$1` and `${name}` stand for
  groups, `$0` for the match, and `$$` for a dollar sign.
- `function replaceWith(self: &Regex, text: str, change: (&Match) => String): String`  
  Replace every match by the result of a function.
- `function split(self: &Regex, text: str): Vector<str>`  
  The pieces between matches.

### Matches

```doom
export struct Matches implements Iterator<Match> {}
```

- `function next(self: &mut Matches): Match | null`

## std/semver

Semantic versions and requirements, following semver.org 2.0.0.

### Version

```doom
export struct Version implements Clone, Display, Equal, Ordered {
    major: u64;
    minor: u64;
    patch: u64;
    prerelease: String;
    build: String;
}
```

- `function parse(text: str): Version | null`
- `function format(self: &Version, out: &mut String): void`
- `function equals(self: &Version, other: &Version): bool`
- `function compare(self: &Version, other: &Version): i32`  
  Build metadata does not affect precedence.

### Requirement

```doom
export struct Requirement implements Display {}
```

Accepted versions such as "^1.2.0", "~1.2", ">=1.0.0 <2.0.0", "1.2.3",
or "*". A plain version means the same as with `^`.

These are the rules for packages of DOOM. Those of npm differ, and
`NpmRange` follows them.

- `function parse(text: str): Requirement | null`
- `function accepts(self: &Requirement, version: &Version): bool`  
  Prereleases only match when a bound names the same release.
- `function format(self: &Requirement, out: &mut String): void`

### NpmRange

```doom
export struct NpmRange implements Display {}
```

Versions with the rules of npm, such as "^1.2.0 || ^2.0.0", "1.x",
"1.0 - 2.0", ">= 1.2 < 3", or "". A plain version only accepts itself.

- `function parse(text: str): NpmRange | null`
- `function accepts(self: &NpmRange, version: &Version): bool`  
  Prereleases only match when a test names the same release with one.
- `function best(self: &NpmRange, versions: []Version): (&Version) | null`  
  The highest accepted version of a list.
- `function format(self: &NpmRange, out: &mut String): void`

## std/set

Hash sets that keep the order of insertion.

### Set

```doom
export struct Set<T> implements Clone {
    readonly length: usize;
}
```

A hash set that iterates in insertion order.

- `function new(): Set<T>`
- `function from(items: []T): Set<T>`  
  Copy the elements of a slice.
- `function isEmpty(self: &Set<T>): bool`
- `function add(self: &mut Set<T>, value: T): bool`  
  Insert a value and return whether it was new.
- `function has<Q = T>(self: &Set<T>, value: Q): bool`
- `function remove<Q = T>(self: &mut Set<T>, value: Q): bool`  
  Remove a value and return whether it was present.
- `function clear(self: &mut Set<T>): void`
- `function iterate(self: &Set<T>): MapKeys<T, bool>`
- `function intoIterator(self: Set<T>): SetElements<T>`  
  Consume the set and yield its elements in insertion order.
- `function isSubsetOf(self: &Set<T>, other: &Set<T>): bool`

### SetElements

```doom
export struct SetElements<T> implements Iterator<T> {}
```

- `function next(self: &mut SetElements<T>): T | null`

### `extend<T extends Copy> Set<T>`

- `function union(self: &Set<T>, other: &Set<T>): Set<T>`
- `function intersection(self: &Set<T>, other: &Set<T>): Set<T>`
- `function difference(self: &Set<T>, other: &Set<T>): Set<T>`

### `extend<T> Set<T> implements Equal`

- `function equals(self: &Set<T>, other: &Set<T>): bool`

### `extend<T extends Display> Set<T> implements Display`

- `function format(self: &Set<T>, out: &mut String): void`

## std/simd

Vectors of numbers that the processor computes in one step.

`simd<T, N>` holds N lanes of an integer or floating-point type. Operators
work on all lanes. The lanes of integer vectors wrap around on overflow,
unlike single integers, because processors cannot check lanes one by one.

### Mask

```doom
export struct Mask<V> implements Clone {}
```

Lanes chosen by a comparison.

- `function select(self: Mask<V>, chosen: V, other: V): V`
- `function and(self: Mask<V>, other: Mask<V>): Mask<V>`
- `function or(self: Mask<V>, other: Mask<V>): Mask<V>`
- `function not(self: Mask<V>): Mask<V>`
- `function any(self: &Mask<V>): bool`
- `function all(self: &Mask<V>): bool`

### `extend<V extends Simd<T>, T> Mask<V>`

- `function lane(self: &Mask<V>, index: usize): bool`  
  Whether a lane is chosen.
- `function count(self: &Mask<V>): usize`  
  Number of chosen lanes.
- `function first(self: &Mask<V>): usize | null`  
  Position of the first chosen lane.

### `extend<V extends Simd<T>, T> V implements Display, Equal`

- `function laneCount(): usize`  
  Number of lanes.
- `function splat(value: T): V`  
  The same number in every lane.
- `function from(items: []T): V`  
  One number for each lane.
- `function load(items: []T): V`  
  Read the first numbers of a slice, which must fill all lanes.
- `function store(self: V, out: []mut T): void`  
  Write all lanes to the start of a slice.
- `function lane(self: &V, index: usize): T`
- `function withLane(self: V, index: usize, value: T): V`  
  A copy with one lane replaced.
- `function format(self: &V, out: &mut String): void`
- `function equals(self: &V, other: &V): bool`
- `function equalTo(self: V, other: V): Mask<V>`
- `function lessThan(self: V, other: V): Mask<V>`
- `function atMost(self: V, other: V): Mask<V>`
- `function greaterThan(self: V, other: V): Mask<V>`
- `function atLeast(self: V, other: V): Mask<V>`
- `function min(self: V, other: V): V`
- `function max(self: V, other: V): V`
- `function clamp(self: V, low: V, high: V): V`
- `function map(self: V, change: (T) => T): V`  
  Apply a function to each lane.
- `function reduce(self: V, combine: (T, T) => T): T`  
  Combine all lanes, starting with the first.
- `function sum(self: V): T`  
  Sum of all lanes. Integers trap on overflow.
- `function minLane(self: V): T`  
  The smallest lane.
- `function maxLane(self: V): T`  
  The largest lane.
- `function reverse(self: V): V`  
  The lanes from last to first.
- `function convert<W extends Simd<U>, U>(self: V): W`  
  Convert each lane like `as` does.

### `extend<V extends Simd<T>, T extends Integer> V`

- `function shiftLeft(self: V, count: u32): V`  
  Shift each lane. The count must be smaller than the width of a lane.
- `function shiftRight(self: V, count: u32): V`  
  Signed lanes keep their sign.
- `function wrappingSum(self: V): T`  
  Sum of all lanes that wraps around.

### `extend<V extends Simd<T>, T extends Float> V`

- `function abs(self: V): V`
- `function sqrt(self: V): V`
- `function dot(self: V, other: V): T`  
  Sum of the products of matching lanes.

## std/sortedmap

A map that keeps its keys in order.

The entries are in blocks, which split when they are full. Lookups are
binary searches, and changes move at most one block.

### SortedMap

```doom
export struct SortedMap<K, V> {
    readonly length: usize;
}
```

- `function new(): SortedMap<K, V>`
- `function isEmpty(self: &SortedMap<K, V>): bool`
- `function set(self: &mut SortedMap<K, V>, key: K, value: V): V | null`  
  Add or replace an entry, also written as `map[key] = value;`. Returns the
  value it replaces.
- `function getOrSet(self: &mut SortedMap<K, V>, key: K, value: V): &mut V`  
  The value of a key, after inserting the given one if there is none.
  
  *counts.getOrSet(word, 0) += 1;
- `function get<Q = K>(self: &SortedMap<K, V>, key: Q): (&V) | null`  
  The key can have another type that compares with those of the map, such as
  `str` for `String`.
- `function getMut<Q = K>(self: &mut SortedMap<K, V>, key: Q): (&mut V) | null`
- `function at<Q = K>(self: &SortedMap<K, V>, key: Q): &V`  
  The value of a key that has to be there, also written as `map[key]`.
- `function atMut<Q = K>(self: &mut SortedMap<K, V>, key: Q): &mut V`
- `function has<Q = K>(self: &SortedMap<K, V>, key: Q): bool`
- `function remove<Q = K>(self: &mut SortedMap<K, V>, key: Q): V | null`
- `function first(self: &SortedMap<K, V>): (&K, &V) | null`  
  The entry with the lowest key.
- `function last(self: &SortedMap<K, V>): (&K, &V) | null`  
  The entry with the highest key.
- `function popFirst(self: &mut SortedMap<K, V>): (K, V) | null`  
  Remove the entry with the lowest key.
- `function popLast(self: &mut SortedMap<K, V>): (K, V) | null`  
  Remove the entry with the highest key.
- `function clear(self: &mut SortedMap<K, V>): void`
- `function iterate(self: &SortedMap<K, V>): SortedEntries<K, V>`  
  All entries in the order of their keys.
- `function keys(self: &SortedMap<K, V>): SortedKeys<K, V>`  
  The keys in their order.
- `function values(self: &SortedMap<K, V>): SortedValues<K, V>`  
  The values in the order of their keys.
- `function intoIterator(self: SortedMap<K, V>): SortedElements<K, V>`  
  Consume the map and yield its keys and values in the order of the keys.
- `function from<Q = K>(self: &SortedMap<K, V>, key: Q): SortedEntries<K, V>`  
  The entries from a key on. Use `takeWhile` for an upper end.

### `extend<K extends Display, V extends Display> SortedMap<K, V> implements Display`

- `function format(self: &SortedMap<K, V>, out: &mut String): void`

### SortedElements

```doom
export struct SortedElements<K, V> implements Iterator<(K, V)> {}
```

- `function next(self: &mut SortedElements<K, V>): (K, V) | null`

### SortedEntries

```doom
export struct SortedEntries<K, V> implements Iterator<(&K, &V)> {}
```

- `function next(self: &mut SortedEntries<K, V>): (&K, &V) | null`

### `extend<K, V> SortedEntries<K, V>`

- `function reverse(self: SortedEntries<K, V>): SortedBackward<K, V>`  
  The same entries from the last to the first.

### SortedBackward

```doom
export struct SortedBackward<K, V> implements Iterator<(&K, &V)> {}
```

- `function next(self: &mut SortedBackward<K, V>): (&K, &V) | null`

### SortedKeys

```doom
export struct SortedKeys<K, V> implements Iterator<&K> {}
```

- `function next(self: &mut SortedKeys<K, V>): (&K) | null`

### SortedValues

```doom
export struct SortedValues<K, V> implements Iterator<&V> {}
```

- `function next(self: &mut SortedValues<K, V>): (&V) | null`

## std/string

Owned text.

### String

```doom
export struct String implements Clone {
    readonly length: usize;
    readonly capacity: usize;
}
```

Owned, growable UTF-8 text. Every `str` method is available on a String.

- `function new(): String`
- `function withCapacity(capacity: usize): String`
- `function from(text: str): String`
- `function fromUtf8(bytes: []u8): String | null`  
  Copy bytes that contain valid UTF-8.
- `function fromUtf8Lossy(bytes: []u8): String`  
  Copy bytes and put a replacement character where they are not UTF-8.
- `function asStr(self: &String): str`
- `function reserve(self: &mut String, additional: usize): void`
- `function push(self: &mut String, text: str): void`
- `function pushOwn(self: &mut String, count: usize): void`  
  Append a copy of the first bytes, which must be whole characters.
- `function pushAscii(self: &mut String, byte: u8): void`  
  Append one ASCII character.
- `function pushChar(self: &mut String, scalar: u32): void`  
  Append a Unicode scalar value.
- `function pop(self: &mut String): u32 | null`  
  Remove the last character and return it, or null when there is none.
- `function pushFixed(self: &mut String, value: f64, places: u32): void`  
  Append a number with a fixed number of decimal places.
- `function fillWidth(self: &mut String, start: usize, width: usize, style: u32): void`  
  Fill the text since an offset up to a width in characters. Templates call
  this for `${value:>8}`. The style is 1 for text on the left, 2 on the right,
  or 3 in the center, and 4 more for zeros instead of spaces.
- `function insert(self: &mut String, at: usize, text: str): void`  
  Insert text at a position, which must be a character boundary.
- `function removeRange(self: &mut String, start: usize, end: usize): void`  
  Remove a range, which must begin and end on character boundaries.
- `function truncate(self: &mut String, length: usize): void`  
  Keep the first `length` bytes, which must end on a character boundary.
- `function clear(self: &mut String): void`
- `function clone(self: &String): String`
- `function drop(self: &mut String): void`

### `extend String implements Display, Equal, Ordered, Hashable`

- `function format(self: &String, out: &mut String): void`
- `function equals(self: &String, other: &String): bool`
- `function compare(self: &String, other: &String): i32`
- `function hash(self: &String, seed: u64): u64`

## std/sync

Sharing data between threads.

### Atomic

```doom
export struct Atomic<T> {}
```

An integer that threads can change together. Every operation is
sequentially consistent.

- `function new(value: T): Atomic<T>`
- `function load(self: &Atomic<T>): T`
- `function store(self: &Atomic<T>, value: T): void`
- `function swap(self: &Atomic<T>, value: T): T`  
  Store a value and return the old one.
- `function add(self: &Atomic<T>, value: T): T`  
  The changes below return the old value and wrap on overflow.
- `function subtract(self: &Atomic<T>, value: T): T`
- `function and(self: &Atomic<T>, value: T): T`
- `function or(self: &Atomic<T>, value: T): T`
- `function compareSwap(self: &Atomic<T>, expected: T, value: T): T`  
  Store a value if the current one is as expected. Returns the old value,
  which equals `expected` on success.
- `function drop(self: &mut Atomic<T>): void`  
  Keeps the value from being copied by accident.

### Arc

```doom
export struct Arc<T> implements Holder<T> {}
```

Shares a value between owners on any thread. The last owner destroys it.

- `function new(value: T): Arc<T>`
- `function share(self: &Arc<T>): Arc<T>`  
  Create another owner of the same value.
- `function get(self: &Arc<T>): &T`
- `function drop(self: &mut Arc<T>): void`

### `extend<T extends Display> Arc<T> implements Display`

- `function format(self: &Arc<T>, out: &mut String): void`

### `extend<T extends Equal> Arc<T> implements Equal`

- `function equals(self: &Arc<T>, other: &Arc<T>): bool`

### `extend<T extends Ordered> Arc<T> implements Ordered`

- `function compare(self: &Arc<T>, other: &Arc<T>): i32`

### `extend<T extends Hashable> Arc<T> implements Hashable`

- `function hash(self: &Arc<T>, seed: u64): u64`

### Mutex

```doom
export struct Mutex<T> {}
```

Gives one thread at a time access to a value. A thread that locks it again
before the first guard ends would wait for itself, which is a panic.

- `function new(value: T): Mutex<T>`
- `function lock(self: &Mutex<T>): MutexGuard<T>`  
  Wait for access, which lasts until the guard is destroyed. A variable
  for a reference from the guard keeps it until the variable ends.
- `function with<R>(self: &Mutex<T>, change: once (&mut T) => R): R`  
  Run a function with access.
- `function drop(self: &mut Mutex<T>): void`

### MutexGuard

```doom
export struct MutexGuard<T> implements Holder<T> {}
```

- `function get(self: &MutexGuard<T>): &T`
- `function getMut(self: &mut MutexGuard<T>): &mut T`
- `function set(self: &mut MutexGuard<T>, value: T): void`
- `function drop(self: &mut MutexGuard<T>): void`

### Condition

```doom
export struct Condition {}
```

Lets threads wait until another thread changes a guarded value.

- `function new(): Condition`
- `function wait<T>(self: &Condition, guard: &mut MutexGuard<T>): void`  
  Release the lock while waiting. Wakeups can be spurious, so call this
  in a loop that tests the awaited state.
- `function waitFor<T>(self: &Condition, guard: &mut MutexGuard<T>, limit: Duration): bool`  
  Like `wait`, but at most for a time. Returns false when it is over.
- `function notifyOne(self: &Condition): void`
- `function notifyAll(self: &Condition): void`
- `function drop(self: &mut Condition): void`

### ReadWriteLock

```doom
export struct ReadWriteLock<T> {}
```

Lets many threads read a value at the same time, or one change it. Worth it
when reading takes long, otherwise a `Mutex` is faster. Threads that wait
for a change go first. A function that runs with access must not ask for
access to the same value again.

- `function new(value: T): ReadWriteLock<T>`
- `function read<R>(self: &ReadWriteLock<T>, use: once (&T) => R): R`  
  Run a function that reads the value.
- `function write<R>(self: &ReadWriteLock<T>, change: once (&mut T) => R): R`  
  Run a function that can change the value.
- `function drop(self: &mut ReadWriteLock<T>): void`

### Once

```doom
export struct Once<T> {}
```

A value that the first thread that needs it creates, such as a table or a
parsed file.

- `function new(): Once<T>`
- `function get(self: &Once<T>, create: once () => T): &T`  
  The value, created by the function if nobody did before. Other threads
  wait meanwhile. The function must not ask for the same value.
- `function drop(self: &mut Once<T>): void`

```doom
export function channel<T>(): (Sender<T>, Receiver<T>)
```

Create a queue that moves values between threads, and between tasks with
`sendAsync`, `receiveAsync`, and `for await`.

```doom
export function boundedChannel<T>(limit: usize): (Sender<T>, Receiver<T>)
```

Sending waits while the queue holds `limit` values.

### Sender

```doom
export struct Sender<T> {}
```

- `function send(self: &Sender<T>, value: T): Result<void, T>`  
  Returns the value when the receiver is gone.
- `function sendAsync(self: &Sender<T>, value: T): Future<Result<void, T>>`  
  Like `send`, but other tasks run while the queue is full.
- `function share(self: &Sender<T>): Sender<T>`  
  Create another sender for the same receiver.
- `function drop(self: &mut Sender<T>): void`

### Receiver

```doom
export struct Receiver<T> implements Iterator<T>, AsyncIterator<T> {}
```

- `function receive(self: &Receiver<T>): T | null`  
  Wait for a value. Returns null after every sender is gone and the
  queue is empty.
- `function receiveWithin(self: &Receiver<T>, limit: Duration): Result<T | null, IoError>`  
  Like `receive`, but fails with `TimedOut` when no value arrives in time.
- `function tryReceive(self: &Receiver<T>): T | null`  
  Return null at once when no value is ready.
- `function receiveAsync(self: &Receiver<T>): Future<T | null>`  
  Like `receive`, but other tasks run meanwhile.
- `function next(self: &mut Receiver<T>): T | null`
- `function nextAsync(self: &mut Receiver<T>): Future<T | null>`
- `function drop(self: &mut Receiver<T>): void`

## std/tar

Archives of files in the tar format, as in `.tar.gz` files together with
`std/compress`.

### EntryKind

```doom
export enum EntryKind implements Clone, Equal {
    File,
    Directory,
    Link(target: String),
}
```

### Entry

```doom
export struct Entry implements Clone {
    name: String;
    kind: EntryKind;
    mode: u32;
    modified: u64;
    bytes: Vector<u8>;
}
```

- `function file(name: str, bytes: []u8): Entry`
- `function isInside(self: &Entry): bool`  
  Whether the name stays inside of the directory that an archive is
  unpacked into. Check this before writing files from others.

```doom
export function packTar(entries: []Entry): Vector<u8> | null
```

Join entries into an archive. The result is null when a value does not fit
into the format, such as a file of 8 GiB.

```doom
export function unpackTar(bytes: []u8): Vector<Entry> | null
```

Take an archive apart. The result is null when it is invalid. The two empty
blocks at the end can be missing, but no part of an entry. Entries that
are neither files, directories, nor symbolic links are left out.

```doom
export function extractTar(bytes: []u8, directory: str): Result<void, IoError>
```

Unpack an archive from anybody into a directory, which is created if it does
not exist. Fails with `InvalidData` for damaged archives, and for entries
that would end up outside of the directory, also by way of a link. Files
that exist are replaced, and nothing is written through links, as long as
nobody else changes the directory meanwhile. Entries before the one that
fails stay.

```doom
export function extractEntries(entries: []Entry, directory: str): Result<void, IoError>
```

Write entries of any archive into a directory, with the same rules as
`extractTar`.

## std/terminal

Programs that people use in a terminal: colors, single keys, passwords, and
the size of the window.

### Style

```doom
export struct Style implements Copy {
    isEnabled: bool;
}
```

Surrounds text with the codes for colors, or leaves it alone:

const style = Style.of(1);
println(style.red("wrong"));

- `function of(file: i64): Style`  
  The style for a file, which is 1 for the output and 2 for errors. It has
  colors when that is a terminal. The variables NO_COLOR and
  CLICOLOR_FORCE decide otherwise.
- `function plain(): Style`
- `function bold(self: Style, text: str): String`
- `function dim(self: Style, text: str): String`
- `function italic(self: Style, text: str): String`
- `function underline(self: Style, text: str): String`
- `function inverse(self: Style, text: str): String`
- `function red(self: Style, text: str): String`
- `function green(self: Style, text: str): String`
- `function yellow(self: Style, text: str): String`
- `function blue(self: Style, text: str): String`
- `function magenta(self: Style, text: str): String`
- `function cyan(self: Style, text: str): String`
- `function color(self: Style, red: u8, green: u8, blue: u8, text: str): String`  
  Any color, which not every terminal can show.
- `function with(self: Style, codes: str, text: str): String`  
  Codes as in "1;31", for everything else.

### WindowSize

```doom
export struct WindowSize implements Copy, Equal, Display {
    columns: u32;
    rows: u32;
}
```

```doom
export function windowSize(): WindowSize | null
```

The size of the window, or null when the output is no terminal.

```doom
export function textWidth(text: str): usize
```

How many columns text needs in a terminal. Most letters of Chinese,
Japanese, and Korean, and emojis, need two. Codes for colors need none.

### Key

```doom
export enum Key implements Copy, Equal {
    Letter(letter: u32),
    Control(letter: u8),
    Alternate(letter: u32),
    Enter,
    Tab,
    BackTab,
    Backspace,
    Delete,
    Insert,
    Escape,
    Up,
    Down,
    Left,
    Right,
    Home,
    End,
    PageUp,
    PageDown,
    Function(number: u8),
    Other,
}
```

A key that somebody pressed. Terminals do not tell all combinations apart:
Control and "i" is Tab, for example, and Control and "m" is Enter.

### Keyboard

```doom
export struct Keyboard {}
```

Gives a program every key at once, instead of whole lines, and does not show
what is typed. Keys such as Control and "c" do not end the program any more.
The terminal goes back to normal when the value is destroyed, at the end of
the program, and after a panic.

let keyboard = Keyboard.open()?;
let text = String.new();
while (true) {
match (keyboard.read()?) {
Letter(letter) => text.pushChar(letter),
Backspace => { text.pop(); },
Escape | Control(_) => { break; },
_ => {},
}
}

- `function open(): Result<Keyboard, IoError>`  
  Fails with `Unsupported` when the input is no terminal.
- `function read(self: &mut Keyboard): Result<Key, IoError>`  
  Wait for the next key. Fails with `BrokenPipe` when the terminal is gone.
- `function readWithin(self: &mut Keyboard, limit: Duration): Result<Key | null, IoError>`  
  Wait for a key, but at most for a time, for example until a game draws
  its next picture. Returns null when it is over.
- `function drop(self: &mut Keyboard): void`

```doom
export function decodeKey(bytes: []u8): (Key, usize) | null
```

The first key in what a terminal sent, and its number of bytes. Null means
that more bytes could follow.

```doom
export function readPassword(question: str): Result<String | null, IoError>
```

Ask for something secret, which the terminal does not show. The question
goes to the errors, so that it is no part of the output. Returns null at the
end of the input. Without a terminal, this reads an ordinary line.

```doom
export const CLEAR_SCREEN = "\x1b[2J\x1b[H"
```

Codes for programs that use the whole window. Print them, then the text.
Rows and columns begin at 1.

```doom
export const CLEAR_LINE = "\r\x1b[2K"
```

```doom
export const HIDE_CURSOR = "\x1b[?25l"
```

```doom
export const SHOW_CURSOR = "\x1b[?25h"
```

```doom
export const ENTER_SCREEN = "\x1b[?1049h"
```

A second screen, so that what was there before comes back at the end.

```doom
export const LEAVE_SCREEN = "\x1b[?1049l"
```

```doom
export function moveTo(row: u32, column: u32): String
```

## std/testing

Checks for tests that show both values when they fail.

```doom
export function assertEqual<T extends Equal = U, U extends Equal = T>(actual: &T, expected: &U): void
```

Fail unless two values are equal. The first is the one the test looks at.
A `String` and a `str` can be compared too.

```doom
export function assertText(actual: str, expected: str): void
```

Fail unless two texts are equal, and show the first line that differs.

```doom
export function assertNear(actual: f64, expected: f64, tolerance: f64): void
```

Fail unless two numbers are at most `tolerance` apart.

## std/thread

Threads. Functions that run on another thread own what they capture, and
everything they use must be ThreadSafe.

### Thread

```doom
export struct Thread<R> {}
```

A running thread. Without a call to `join` it finishes on its own, and it
stops when the program ends.

- `function start(run: (move once () => R) & ThreadSafe): Result<Thread<R>, IoError>`  
  Fails when the system has no threads or cannot start another one.
- `function join(self: &mut Thread<R>): R`  
  Wait for the thread and return its result.
- `function drop(self: &mut Thread<R>): void`

```doom
export function processorCount(): usize
```

Number of threads that can run at the same time.

```doom
export function yieldNow(): void
```

Let other threads run.

```doom
export function parallelFor(count: usize, run: ((usize) => void) & ThreadSafe): void
```

Call a function for every index below a count, spread over the processors.
Returns when all calls are done.

```doom
export function parallelMap<T extends ThreadSafe, U extends ThreadSafe>(items: []T, change: ((&T) => U) & ThreadSafe): Vector<U>
```

Transform the elements of a slice in parallel, keeping their order.

## std/time

Durations, clocks, and calendar dates in UTC.

### Duration

```doom
export struct Duration implements Add, Display, Equal, Negate, Ordered, Scale<i64>, Subtract {
    readonly nanoseconds: i64;
}
```

A signed span of time with nanosecond precision, up to about 292 years.

- `function fromNanoseconds(count: i64): Duration`
- `function fromMicroseconds(count: i64): Duration`
- `function fromMilliseconds(count: i64): Duration`
- `function fromSeconds(count: i64): Duration`
- `function milliseconds(self: Duration): i64`
- `function seconds(self: Duration): f64`
- `function add(self: &Duration, other: &Duration): Duration`  
  What the operators do.
- `function subtract(self: &Duration, other: &Duration): Duration`
- `function scale(self: &Duration, factor: i64): Duration`
- `function negate(self: &Duration): Duration`
- `function plus(self: Duration, other: Duration): Duration`
- `function minus(self: Duration, other: Duration): Duration`
- `function times(self: Duration, factor: i64): Duration`
- `function equals(self: &Duration, other: &Duration): bool`
- `function compare(self: &Duration, other: &Duration): i32`
- `function format(self: &Duration, out: &mut String): void`  
  Such as "1.50s", "20.0ms", or "350ns".

### Instant

```doom
export struct Instant {}
```

A point on a clock that never goes backwards, for measuring.

- `function now(): Instant`
- `function elapsed(self: &Instant): Duration`
- `function since(self: &Instant, earlier: &Instant): Duration`

```doom
export function sleep(duration: Duration): void
```

```doom
export function unixNanoseconds(): i64
```

Nanoseconds since 1970-01-01T00:00:00Z.

### DateTime

```doom
export struct DateTime implements Display, Equal, Ordered {
    year: i32;
    month: u32;
    day: u32;
    hour: u32;
    minute: u32;
    second: u32;
    nanosecond: u32;
}
```

A date and time in UTC in the Gregorian calendar.

- `function now(): DateTime`
- `function fromUnix(nanoseconds: i64): DateTime`
- `function fromUnixSeconds(seconds: i64): DateTime`
- `function fromDate(year: i32, month: u32, day: u32): DateTime | null`  
  The start of a day, or null when there is no such day.
- `function unixSeconds(self: &DateTime): i64`  
  Seconds since the Unix epoch.
- `function weekday(self: &DateTime): u32`  
  Day of the week from 0 for Sunday to 6 for Saturday.
- `function dayOfYear(self: &DateTime): u32`  
  Day of the year, from 1 for the first of January.
- `function startOfDay(self: &DateTime): DateTime`  
  Midnight at the start of the same day.
- `function parse(text: str): DateTime | null`  
  Parse "2024-05-01T12:30:00Z" with an optional fraction and offset.
- `function plusSeconds(self: &DateTime, seconds: i64): DateTime`
- `function plus(self: &DateTime, duration: Duration): DateTime`  
  The time after a duration, or before it when that is negative.
- `function plusMonths(self: &DateTime, count: i32): DateTime`  
  The same day of a later month, or of an earlier one when the count is
  negative. The 31st becomes the last day of a shorter month.
- `function since(self: &DateTime, earlier: &DateTime): Duration`  
  How long ago an earlier time was, negative for a later one. Beyond 292
  years, this is the longest duration.
- `@caller function toText(self: &DateTime, pattern: str): String`  
  Write the time in a form of its own, with the fields of `strftime`:
  
  %Y 2024   %m 05   %d 01   %H 14   %M 30   %S 09   %f 250000 (microseconds)
  %y 24     %b May  %B May  %a Wed  %A Wednesday
  %I 02     %p PM   %j 122  %F is %Y-%m-%d   %T is %H:%M:%S   %% is a percent sign
  
  Names are English. Another letter after a percent sign is a mistake in
  the program, and panics.
- `@caller function parseText(text: str, pattern: str): DateTime | null`  
  Read a time in a form of its own, with the fields that `toText` writes
  except %j, %a, and %A. Upper and lower case of names are the same, and
  fields that are missing in the pattern are those of 1970-01-01.
  
  DateTime.parseText("01/May/2024:14:30:09", "%d/%b/%Y:%H:%M:%S")
- `function equals(self: &DateTime, other: &DateTime): bool`
- `function compare(self: &DateTime, other: &DateTime): i32`
- `function toHttp(self: &DateTime): String`  
  The form of dates in HTTP, such as "Sun, 06 Nov 1994 08:49:37 GMT".
- `function format(self: &DateTime, out: &mut String): void`  
  RFC 3339, with milliseconds when there is a fraction.

```doom
export function isLeapYear(year: i32): bool
```

```doom
export function daysInMonth(year: i32, month: u32): u32
```

## std/timezone

Time zones, with the offsets of the past and the rules for the future.

The zones come from the database of the system: the files in
/usr/share/zoneinfo, or in the directory that `TZDIR` names, and the ICU
library on Windows 10 and later. A program can also bring a file of the
database and use `fromBytes`.

const zone = TimeZone.load("Europe/Berlin")?;
println(zone.at(&DateTime.now()));

### ZoneOffset

```doom
export struct ZoneOffset implements Clone, Display, Equal {
    seconds: i32;
    isDaylight: bool;
    abbreviation: String;
}
```

How far local time is ahead of UTC.

- `function equals(self: &ZoneOffset, other: &ZoneOffset): bool`
- `function format(self: &ZoneOffset, out: &mut String): void`  
  Such as "+02:00".

### TimeZone

```doom
export struct TimeZone implements Clone {
    readonly name: String;
}
```

- `function utc(): TimeZone`
- `function fixed(seconds: i32): TimeZone`  
  A zone that never changes. `seconds` is positive to the east.
- `function load(name: str): Result<TimeZone, IoError>`  
  Look up a zone by the name that the IANA gave it. Fails with `NotFound`
  for unknown names, and `Unsupported` on systems without zones.
- `function local(): Result<TimeZone, IoError>`  
  The zone of the user: the one that `TZ` names, or that of the system.
- `function fromBytes(name: str, bytes: []u8): TimeZone | null`  
  Read a file of the database, in the format of RFC 9636.
- `function fromRule(text: str): TimeZone | null`  
  A zone from a rule of POSIX, such as "CET-1CEST,M3.5.0,M10.5.0/3".
- `function offsetAt(self: &TimeZone, time: &DateTime): ZoneOffset`  
  The offset at a time in UTC.
- `function at(self: &TimeZone, time: &DateTime): ZonedTime`  
  What clocks in this zone show at a time in UTC.
- `function resolve(self: &TimeZone, local: &DateTime): ZonedTime`  
  The time at which clocks in this zone show a date and time. When clocks
  are set back, some times happen twice, and the result is the first one.
  Times that are skipped move forward by the length of the gap.
- `function isAmbiguous(self: &TimeZone, local: &DateTime): bool`  
  Whether clocks in this zone skip a date and time, or show it twice.

### ZonedTime

```doom
export struct ZonedTime implements Clone, Display, Equal, Ordered {
    utc: DateTime;
    local: DateTime;
    offset: ZoneOffset;
}
```

A moment, and what clocks somewhere show then.

- `function clone(self: &ZonedTime): ZonedTime`
- `function equals(self: &ZonedTime, other: &ZonedTime): bool`  
  Equal when they are the same moment, wherever that is.
- `function compare(self: &ZonedTime, other: &ZonedTime): i32`
- `function format(self: &ZonedTime, out: &mut String): void`  
  RFC 3339, such as "2024-05-01T14:30:00+02:00".

## std/tls

Encrypted connections, for clients and servers.

The library of the system encrypts and checks certificates: Secure
Transport on macOS, Schannel on Windows, and OpenSSL on Linux, which must
be installed there. Other systems report `Unsupported`.

### TlsOptions

```doom
export struct TlsOptions implements Clone {
    protocols: Vector<String>;
    certificate: Vector<u8> | null;
}
```

What a client expects from a server.

- `function new(): TlsOptions`

```doom
export function certificatesFromPem(text: str): Result<Vector<Vector<u8>>, IoError>
```

The certificates in a PEM file, in DER.

### TlsServer

```doom
export struct TlsServer implements Clone {}
```

The certificate and the key of a server.

- `function fromPem(certificates: str, key: str, protocols: []str): Result<TlsServer, IoError>`  
  Read a chain of certificates, with that of the server first, and its
  key without a password, both in PEM. `protocols` are those that the
  server speaks, the best one first.
  
  Windows only reads keys that begin with "BEGIN PRIVATE KEY". On macOS,
  the library never agrees on a protocol for a server.
- `function fromFiles(certificates: str, key: str, protocols: []str): Result<TlsServer, IoError>`  
  Read the certificates and the key from files.
- `function share(self: &TlsServer): TlsServer`  
  Use the same certificate in another task or thread.
- `function clone(self: &TlsServer): TlsServer`

### TlsStream

```doom
export struct TlsStream implements Reader, Writer {}
```

A connection that closes on destruction.

- `function connect(host: str, port: u16): Result<TlsStream, IoError>`
- `function over(stream: TcpStream, host: str): Result<TlsStream, IoError>`  
  Encrypt an open connection. The certificate of the server must belong to
  `host` and lead to a root that the system trusts, or the result is
  `Untrusted`. Limits for the time that operations take come from `stream`.
- `function overWith(stream: TcpStream, host: str, options: &TlsOptions): Result<TlsStream, IoError>`
- `function accept(stream: TcpStream, server: &TlsServer): Result<TlsStream, IoError>`  
  The side of the server for a connection that it accepted.
- `function protocol(self: &TlsStream): String`  
  The protocol that both sides agreed on, or an empty text.
- `function read(self: &mut TlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes. Zero means that the peer finished sending.
  A connection that ends without saying so is an error, because somebody
  else could have cut it.
- `function write(self: &mut TlsStream, bytes: []u8): Result<void, IoError>`  
  Write every byte.
- `function transport(self: &mut TlsStream): &mut TcpStream`  
  The connection below, to change how long operations wait.

### AsyncTlsStream

```doom
export struct AsyncTlsStream {}
```

A connection whose reads and writes let other tasks run.

- `async function over(stream: AsyncStream, host: String, options: TlsOptions): Result<AsyncTlsStream, IoError>`  
  Encrypt an open connection to a server, like `TlsStream.overWith`.
- `async function accept(stream: AsyncStream, server: TlsServer): Result<AsyncTlsStream, IoError>`  
  The side of the server for a connection that it accepted.
- `function protocol(self: &AsyncTlsStream): String`  
  The protocol that both sides agreed on, or an empty text.
- `async function read(self: &mut AsyncTlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append up to `limit` bytes. Zero means that the peer finished sending.
- `function tryRead(self: &mut AsyncTlsStream, limit: usize, out: &mut Vector<u8>): Result<usize, IoError>`  
  Append what has already arrived, or fail with `WouldBlock`.
- `function tryWrite(self: &mut AsyncTlsStream, bytes: []u8): Result<usize, IoError>`  
  Write what fits, or fail with `WouldBlock`. The next call then has to
  begin with the same bytes.
- `function ready(self: &AsyncTlsStream): Future<void>`  
  Wait until the attempt that failed with `WouldBlock` can continue.
- `async function write(self: &mut AsyncTlsStream, bytes: []u8): Result<void, IoError>`  
  Write every byte. A write that was canceled ends the connection.

## std/toml

TOML 1.0 documents, read into Json values. Dates become text.

### TomlError

```doom
export struct TomlError implements Display {
    message: String;
    line: u32;
}
```

- `function format(self: &TomlError, out: &mut String): void`

```doom
export function parse(text: str): Result<Json, TomlError>
```

```doom
export function writeKey(key: str, out: &mut String): void
```

Append a key, quoted when needed.

## std/unicode

Text of all languages: upper and lower case, kinds of characters, what a
reader sees as one character, and different spellings of the same text.

println(toUpper("straße"));                          // STRASSE
println(`${graphemes("👩‍🚀e\u{301}").count()}`);      // 2
assert(compose("e\u{301}") == "é");

Methods such as `toUpperAscii` are faster and enough for keywords and the names
of headers. A character is a `u32` here, as `text.chars()` gives it. The rules do
not depend on a language, so that `toUpper("i")` is always "I", also for Turkish.

```doom
export function toUpper(text: str): String
```

```doom
export function toLower(text: str): String
```

```doom
export function foldCase(text: str): String
```

Text in a form that is the same for upper and lower case, to compare it or to
use it as a key. It is not meant to be shown.

```doom
export function equalsIgnoreCase(left: str, right: str): bool
```

```doom
export function isUpper(char: u32): bool
```

```doom
export function isLower(char: u32): bool
```

```doom
export function isLetter(char: u32): bool
```

A letter of any alphabet, also of those without upper and lower case.

```doom
export function isNumber(char: u32): bool
```

A digit or another sign for a number, such as "½" and "Ⅳ".

```doom
export function isLetterOrNumber(char: u32): bool
```

```doom
export function isMark(char: u32): bool
```

A sign that belongs to the character before it, such as an accent.

```doom
export function isPunctuation(char: u32): bool
```

```doom
export function isSymbol(char: u32): bool
```

Signs such as "+", "€", and pictures.

```doom
export function isSpace(char: u32): bool
```

```doom
export function graphemes(text: str): Graphemes
```

The parts of a text that a reader sees as one character each. A picture of a
family is made of several characters, and so can be a letter with an accent.
Move a cursor, cut, and count by them.

### Graphemes

```doom
export struct Graphemes implements Iterator<str> {}
```

- `function next(self: &mut Graphemes): str | null`

```doom
export function displayWidth(text: str): usize
```

The columns that a text takes up in most terminals. Letters of Chinese,
Japanese, and Korean and most pictures take two, and accents none.

```doom
export function compose(text: str): String
```

Write every letter with an accent as one character where there is one. This is
the form called NFC, in which most text already is. Bring text from different
sources into it before you compare it, such as the names of files on macOS.

```doom
export function decompose(text: str): String
```

Write accents as characters of their own, the form called NFD.

## std/uri

Percent-encoding and URI parsing from RFC 3986.

```doom
export function encodeComponent(text: str): String
```

Encode text for use as one component, such as a query value.

```doom
export function decodeComponent(text: str): String | null
```

Returns null for malformed escapes and text that is not UTF-8.

### Uri

```doom
export struct Uri {
    scheme: str | null;
    user: str | null;
    host: str | null;
    port: u16 | null;
    path: str;
    query: str | null;
    fragment: str | null;
}
```

The parts of a URI, still encoded. Absent parts are null.

- `function parse(text: str): Uri | null`
- `function parameters(self: &Uri): Vector<(String, String)>`  
  Decoded pairs of a query such as "a=1&b=2". Plus signs mean spaces.

```doom
export function resolveUri(base: str, reference: str): String | null
```

The URI that a reference means inside of a document at `base`, which must
have a scheme.

## std/uuid

Universally unique identifiers, following RFC 9562.

### Uuid

```doom
export struct Uuid implements Clone, Display, Equal, Hashable, Ordered {
    bytes: [u8; 16];
}
```

- `function random(): Result<Uuid, IoError>`  
  Version 4: random.
- `function timed(): Result<Uuid, IoError>`  
  Version 7: begins with the time, so later ones sort higher, which
  suits the keys of databases.
- `function parse(text: str): Uuid | null`  
  Read the form `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`.
- `function version(self: &Uuid): u8`
- `function format(self: &Uuid, out: &mut String): void`
- `function equals(self: &Uuid, other: &Uuid): bool`
- `function compare(self: &Uuid, other: &Uuid): i32`
- `function hash(self: &Uuid, seed: u64): u64`

## std/vector

Growable arrays.

### Vector

```doom
export struct Vector<T> implements Clone {
    readonly length: usize;
    readonly capacity: usize;
}
```

A growable array that owns its elements.

- `function new(): Vector<T>`
- `function withCapacity(capacity: usize): Vector<T>`
- `function of<const N: usize>(items: [T; N]): Vector<T>`  
  Move the elements of an array into a vector, as in `Vector.of([a, b])`.
  `from` copies them instead, and takes any slice.
- `function filled(value: T, length: usize): Vector<T>`  
  As many copies of a value as wanted, such as `Vector.filled(0.0, rows * columns)`.
  `[0.0; 64]` is an array, whose length is known while compiling.
- `function from(items: []T): Vector<T>`  
  Copy the elements of a slice. `of` moves those of an array.
- `unsafe function fromRaw(data: *mut T, length: usize): Vector<T>`  
  Take over storage from `allocate` in which every element is initialized.
- `function clone(self: &Vector<T>): Vector<T>`
- `function isEmpty(self: &Vector<T>): bool`
- `function reserve(self: &mut Vector<T>, additional: usize): void`  
  Make room for more elements.
- `unsafe function spare(self: &mut Vector<T>, count: usize): *mut T`  
  Room for more elements behind the last one. `assumeWritten` adds those
  that were written there.
- `unsafe function assumeWritten(self: &mut Vector<T>, count: usize): void`
- `function push(self: &mut Vector<T>, value: T): void`
- `function pop(self: &mut Vector<T>): T | null`
- `function at(self: &Vector<T>, index: usize): &T`
- `function atMut(self: &mut Vector<T>, index: usize): &mut T`
- `function get(self: &Vector<T>, index: usize): (&T) | null`
- `function last(self: &Vector<T>): (&T) | null`
- `function asSlice(self: &Vector<T>): []T`
- `function asMutSlice(self: &mut Vector<T>): []mut T`
- `function insert(self: &mut Vector<T>, index: usize, value: T): void`
- `function removeAt(self: &mut Vector<T>, index: usize): T`  
  Remove an element and close the gap.
- `function removeRange(self: &mut Vector<T>, start: usize, end: usize): void`  
  Remove the elements from `start` up to but not including `end`.
- `function retain(self: &mut Vector<T>, keep: (&T) => bool): void`  
  Remove the elements for which the function returns false.
- `function dedupBy(self: &mut Vector<T>, isSame: (&T, &T) => bool): void`  
  Remove elements that are the same as the kept one before them. The
  function gets that one first.
- `function swapRemove(self: &mut Vector<T>, index: usize): T`  
  Remove an element by moving the last one into its place.
- `function truncate(self: &mut Vector<T>, length: usize): void`
- `function clear(self: &mut Vector<T>): void`
- `function append(self: &mut Vector<T>, items: []T): void`  
  Append copies of the elements of a slice.
- `function pushAll(self: &mut Vector<T>, items: Vector<T>): void`  
  Append the elements of another vector without copies.
- `function repeatEnd(self: &mut Vector<T>, distance: usize, count: usize): void`  
  Append copies of the elements that start `distance` before the end, and
  repeat them until `count` were added.
- `function resize(self: &mut Vector<T>, length: usize, value: T): void`
- `function swap(self: &mut Vector<T>, left: usize, right: usize): void`
- `function intoIterator(self: Vector<T>): VectorIterator<T>`  
  Consume the vector and yield its elements in order.
- `function drop(self: &mut Vector<T>): void`

### VectorIterator

```doom
export struct VectorIterator<T> implements Iterator<T> {}
```

- `function next(self: &mut VectorIterator<T>): T | null`
- `function drop(self: &mut VectorIterator<T>): void`  
  Destroy the elements that were not taken.

### `extend<T extends Display> Vector<T> implements Display`

- `function format(self: &Vector<T>, out: &mut String): void`

### `extend<T extends Equal> Vector<T>`

- `function dedup(self: &mut Vector<T>): void`  
  Remove repeated elements that follow each other. Sort first to keep each value once.

### `extend<T extends Equal> Vector<T> implements Equal`

- `function equals(self: &Vector<T>, other: &Vector<T>): bool`

### `extend<T extends Ordered> Vector<T> implements Ordered`

- `function compare(self: &Vector<T>, other: &Vector<T>): i32`

### `extend<T extends Hashable> Vector<T> implements Hashable`

- `function hash(self: &Vector<T>, seed: u64): u64`

## std/watch

Notice changes to files, for programs that build, reload, or synchronize.

### ChangeKind

```doom
export enum ChangeKind implements Copy, Equal, Display {
    Added,
    Changed,
    Removed,
}
```

### Change

```doom
export struct Change implements Clone, Equal, Display {
    kind: ChangeKind;
    path: String;
}
```

### Watcher

```doom
export struct Watcher {
    ignored: Vector<String>;
    pause: Duration;
}
```

Compares a file, or everything below a directory, with how it was before.

let watcher = Watcher.new("src");
while (true) {
for (const change of &watcher.wait(null)) { println(change); }
}

This looks at the size and the time of every file, which works on all systems
and for network drives. A thousand files take some milliseconds, so leave out
directories with very many of them.

- `function new(path: str): Watcher`
- `function changes(self: &mut Watcher): Vector<Change>`  
  Everything that changed since the last call, sorted by path. The first
  call remembers how things are and returns nothing. A directory is listed
  when it appears or goes away, and so is everything inside of it.
  
  Async programs call this between two calls of `sleep` of `std/async`.
- `function wait(self: &mut Watcher, limit: Duration | null): Vector<Change>`  
  Wait until something changes. The result is empty if nothing did within
  the limit. Null waits forever.

## std/web

Parts of web applications: routes, forms, cookies, and files for browsers.

### Router

```doom
export struct Router<T> {}
```

Finds what belongs to the method and the path of a request, often a
function. In a pattern, ":name" stands for one part of the path and "*name"
at the end for all the rest: "/users/:id/posts" or "/files/*path". Fixed
parts win over names, no matter which route was added first.

- `function new(): Router<T>`
- `function get(self: &mut Router<T>, pattern: str, value: T): void`
- `function post(self: &mut Router<T>, pattern: str, value: T): void`
- `function put(self: &mut Router<T>, pattern: str, value: T): void`
- `function patch(self: &mut Router<T>, pattern: str, value: T): void`
- `function delete(self: &mut Router<T>, pattern: str, value: T): void`
- `function add(self: &mut Router<T>, method: str, pattern: str, value: T): void`  
  Add a route. Panics when the pattern is wrong or already taken.
- `function find(self: &Router<T>, request: &Request): Result<Route<T>, Response>`  
  The route of a request, or the response for requests without one: 404,
  405 when the path only has other methods, or the methods for OPTIONS.
  HEAD finds the routes of GET.

### Route

```doom
export struct Route<T> {
    value: &T;
    parameters: Parameters;
}
```

### Parameters

```doom
export struct Parameters {}
```

The parts of a path that the names of a pattern stand for.

- `function get(self: &Parameters, name: str): str`  
  The decoded part for a name. It can contain any character, also a
  slash, so check it before it becomes a file name.

```doom
export function redirect(target: str): Response
```

A response that sends the browser to another address. The status is 303,
so the browser continues with GET.

```doom
export function html(status: u16, content: str): Response
```

```doom
export function escapeHtml(text: str): String
```

Text that shows as it is in HTML, also inside of quoted attributes.

```doom
export function readForm(request: &Request): Vector<(String, String)> | null
```

The fields of a form that a browser sent without files.

### FormPart

```doom
export struct FormPart implements Clone {
    name: String;
    fileName: String | null;
    contentType: String | null;
    bytes: Vector<u8>;
}
```

One field of a form with files.

```doom
export function readMultipart(request: &Request): Vector<FormPart> | null
```

The fields and files of a form with `enctype="multipart/form-data"`, or
null when the body is something else or damaged.

```doom
export function readCookie(request: &Request, name: str): str | null
```

The value of a cookie that the browser sent.

### SameSite

```doom
export enum SameSite {
    Strict,
    Lax,
    None,
}
```

### Cookie

```doom
export struct Cookie implements Clone {
    name: String;
    value: String;
    path: String;
    maxAge: Duration | null;
    secure: bool;
    httpOnly: bool;
    sameSite: SameSite;
}
```

A cookie for the browser. A new one is safe for a session: scripts cannot
read it, and it only travels over encrypted connections, or to localhost.

- `function new(name: str, value: str): Cookie`
- `function set(self: &Cookie, response: &mut Response): void`  
  Add the cookie to a response. Panics when a part has characters that
  cookies cannot have. Encode free text, for example with `std/uri`.
- `function remove(self: &Cookie, response: &mut Response): void`  
  Tell the browser to forget the cookie.

```doom
export function contentType(path: str): str
```

The type of a file by the end of its name.

```doom
export function fileResponse(request: &Request, root: str, path: str): Response
```

Answer with a file below `root`. The path is relative and decoded, such as
the rest of a route. Directories answer with their "index.html". Everything
that is missing, hidden, or outside of `root` gets a 404. Browsers can ask
for a part of the file and whether it changed.

```doom
export function fileRequest(method: str, target: str, path: str): Result<Request, IoError>
```

A request that uploads a file, for `Client` and `AsyncClient` in `std/http`.
The file stays out of the memory:

client.send(url, fileRequest("PUT", "/backup.zip", "backup.zip")?)?;

```doom
export function serverEvent(name: str, data: str): String
```

The text of an event for a page that listens with `EventSource`. Send a
response with the content type "text/event-stream" from `Response.stream`,
and one such text as each part. Without a name, the page gets a "message".

## std/websocket

WebSockets, for messages in both directions over one connection, following
RFC 6455. Compression is not supported.

let socket = WebSocket.connect("wss://example.com/chat")?;
socket.send("hello")?;
const answer = socket.receive()?;

A server of `std/http` answers a request with `upgradeWebSocket`, and any
number of connections share a thread. Without `std/http`, accept connections
with `std/net` and give each one to a thread that calls `WebSocket.accept`.

### WebSocketMessage

```doom
export enum WebSocketMessage implements Clone {
    Text(text: String),
    Binary(bytes: Vector<u8>),
}
```

### WebSocket

```doom
export struct WebSocket {
    limit: usize;
    target: String;
    headers: Headers;
}
```

- `function connect(url: str): Result<WebSocket, IoError>`  
  Connect to a `ws` or `wss` address.
- `function accept(stream: TcpStream): Result<WebSocket, IoError>`  
  Answer the request of a client on a connection that was just accepted.
- `function stream(self: &mut WebSocket): &mut TcpStream`  
  The TCP connection, for timeouts.
- `function send(self: &mut WebSocket, text: str): Result<void, IoError>`
- `function sendBytes(self: &mut WebSocket, bytes: []u8): Result<void, IoError>`
- `function receive(self: &mut WebSocket): Result<WebSocketMessage | null, IoError>`  
  Wait for the next message. Null when the other side closed the
  connection. Answers questions whether this side is still there.
- `function close(self: &mut WebSocket): Result<void, IoError>`  
  Tell the other side that no more messages follow.

```doom
export function isSameOrigin(headers: &Headers): bool
```

Whether a request comes from a page of this server, or from a program that
is not a browser. Browsers let every website connect to any server with the
cookies of the user, but they tell from where in the header "Origin".

```doom
export function upgradeWebSocket(request: &Request, handle: (move once (AsyncWebSocket) => Future<void>) & ThreadSafe): Response
```

Answer a request with a WebSocket, and run a function with it.

router.get("/echo", (request) => upgradeWebSocket(&request, echo));

async function echo(given: AsyncWebSocket): void {
let socket = given;
while ((await socket.receive()) is Ok(Some(message))) {
if (message is Text(text)) { const _ = await socket.send(&text); }
}
}

Refuses pages of other websites. If those may connect, check the header
"Origin" yourself and call `upgradeWebSocketFromAnywhere`.

```doom
export function upgradeWebSocketFromAnywhere(request: &Request, handle: (move once (AsyncWebSocket) => Future<void>) & ThreadSafe): Response
```

The same without a look at the website that wants to connect.

### WebSocketSender

```doom
export struct WebSocketSender {}
```

Sends messages to one side of a connection. Every thread can have one, so
a server can send news to all clients:

for (const member of &members) { const _ = member.send("hello"); }

- `function share(self: &WebSocketSender): WebSocketSender`
- `function send(self: &WebSocketSender, text: str): Result<void, IoError>`  
  Send a text without waiting. Fails when the connection ended. If the
  other side is so slow that more than 16 MiB wait for it, this ends the
  connection.
- `function sendBytes(self: &WebSocketSender, bytes: []u8): Result<void, IoError>`
- `function close(self: &WebSocketSender): void`  
  Tell the other side that no more messages follow.
- `function isOpen(self: &WebSocketSender): bool`

### AsyncWebSocket

```doom
export struct AsyncWebSocket {
    limit: usize;
    timeout: Duration;
}
```

A WebSocket for async functions. It closes when the value goes away.

- `async function connect(client: &AsyncClient, url: str): Result<AsyncWebSocket, IoError>`  
  Connect to a `ws` or `wss` address. The client decides about headers,
  certificates, and how long this may take.
  
  let socket = (await AsyncWebSocket.connect(&AsyncClient.new(), "wss://example.com/chat"))?;
- `function sender(self: &AsyncWebSocket): WebSocketSender`  
  Send from other tasks and threads while this one receives.
- `async function send(self: &AsyncWebSocket, text: str): Result<void, IoError>`  
  Send a text and wait until the system has taken it.
- `async function sendBytes(self: &AsyncWebSocket, bytes: []u8): Result<void, IoError>`
- `async function receive(self: &mut AsyncWebSocket): Result<WebSocketMessage | null, IoError>`  
  Wait for the next message. Null when one of the sides closed the
  connection. Nothing is lost if you stop waiting, for example with
  `timeout`, and call this again.
- `async function close(self: &mut AsyncWebSocket): void`  
  Tell the other side that no more messages follow, and wait for its
  answer, but not longer than for a sign of life.
- `function drop(self: &mut AsyncWebSocket): void`

## std/xml

Reads and writes XML, such as feeds, SVG images, and the files inside of
office documents.

const feed = parseXml(text)?;
for (const item of feed.find("channel")!.all("item")) { println(item.textOf("title") ?? "no title"); }

Entities that a document defines itself are errors, because they can make
small documents huge or lead to other files.
Deeper documents are errors.

### XmlError

```doom
export struct XmlError implements Clone, Display {
    message: String;
    line: usize;
    column: usize;
}
```

What went wrong, and where.

- `function format(self: &XmlError, out: &mut String): void`

### XmlNode

```doom
export enum XmlNode implements Clone, Equal {
    Element(element: XmlElement),
    Text(text: String),
}
```

### XmlElement

```doom
export struct XmlElement implements Clone, Display, Equal {
    name: String;
    attributes: Vector<(String, String)>;
    children: Vector<XmlNode>;
}
```

- `function new(name: str): XmlElement`
- `function withText(name: str, text: str): XmlElement`  
  An element with nothing but text in it.
- `function attribute(self: &XmlElement, name: str): str | null`
- `function setAttribute(self: &mut XmlElement, name: str, value: str): void`  
  Add an attribute, or change the one with this name.
- `function add(self: &mut XmlElement, child: XmlElement): void`
- `function addText(self: &mut XmlElement, text: str): void`
- `function elements(self: &XmlElement): Vector<&XmlElement>`  
  The elements directly inside of this one.
- `function find(self: &XmlElement, name: str): &XmlElement | null`  
  The first element with a name directly inside of this one.
- `function all(self: &XmlElement, name: str): Vector<&XmlElement>`  
  All elements with a name directly inside of this one.
- `function text(self: &XmlElement): String`  
  All text inside of this element and those in it.
- `function textOf(self: &XmlElement, name: str): String | null`  
  The text of the first element with a name.
- `function format(self: &XmlElement, out: &mut String): void`  
  The element as XML, without any added space.
- `function toPrettyString(self: &XmlElement): String`  
  The element with a line for each one that has no text next to it.
- `function toDocument(self: &XmlElement): String`  
  A whole document, which begins with the version of XML.

```doom
export function escapeXml(text: str): String
```

Text with marks in place of the characters that mean something in XML.

```doom
export function parseXml(text: str): Result<XmlElement, XmlError>
```

Read a document and return its outermost element. Comments and processing
instructions are left out, and so is the space that puts elements on their own
lines.

## std/zip

ZIP archives with the entries of `std/tar`. Archives and files stay below
4 GiB, and encrypted archives cannot be read.

```doom
export function packZip(entries: []Entry): Vector<u8> | null
```

Join entries into an archive. The result is null when they do not fit into
the format, which has room for 65534 entries. Times are kept in steps of two
seconds, from 1980 to 2107.

```doom
export function unpackZip(bytes: []u8, limit: usize): Result<Vector<Entry>, CompressError>
```

Take an archive apart. All files together may have up to `limit` bytes, so
that a small archive cannot fill the memory. Names are not checked, so use
`extractZip` to write files.

```doom
export function extractZip(bytes: []u8, directory: str, limit: usize): Result<void, IoError>
```

Unpack an archive from anybody into a directory, with the rules of
`extractTar`. All files together may have up to `limit` bytes.

