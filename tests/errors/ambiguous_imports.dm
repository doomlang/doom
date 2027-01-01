// Some names are in two modules of the standard library.
async function later(): void {
    await yieldNow(); //! unknown name 'yieldNow', import it from "std/async"
    await sleep(1); //! unknown name 'sleep', import it from "std/async"
}

function main(): void {
    yieldNow(); //! unknown name 'yieldNow', import it from "std/thread"
    sleep(1); //! unknown name 'sleep', import it from "std/time"
    println("a".bytes()[0].isSpace()); //! u8 has no method 'isSpace', call 'isSpace(...)' of std/ascii
    const _ = later();
}
