function main() {
    let value = 1;
    unsafe { pointerWrite(&mut value, 2); } //! unknown name 'pointerWrite', import it from "std/memory"
}
