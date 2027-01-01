// Closures and blocks that can wait.
import { yieldNow } from "std/async";

struct Store { names: Vector<String>; }

async function take(action: move (i32) => Future<i32>): i32 { return await action(1); }

async function wrong(): void {
    const store = Store { names: Vector.new() };
    let count = 1;
    const _n = async move () => { await yieldNow(); count += 1; }; //! calls of this function can overlap, so they cannot change 'count', put it in a 'Cell' or 'Mutex'
    const _m = async () => { count += 1; println(count); }; //! calls of this function can overlap, so they cannot change 'count', put it in a 'Cell' or 'Mutex'
    const _a = async move () => { await yieldNow(); return store.names.length; }; //! every call of this function uses 'store', put it in an 'Arc' or 'Rc' to share it
    const _b = await take(async (value) => { await yieldNow(); return value + count; }); //! this function must own 'count', write 'move' before its parameters
    const _c = async (): i32 => { await yieldNow(); }; //! this function can end without returning i32
    const _d = async () => { await 5; }; //! 'await' needs a Future, found i32
    const _e = () => { await yieldNow(); }; //! 'await' is only allowed in async functions, write 'async' before the parameters
}

function main(): void {}
