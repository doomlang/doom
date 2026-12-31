// References stored through the guard of a lock must live as long as the lock.
import { Mutex, MutexGuard } from "std/sync";
struct Holder { m: &Mutex<Vector<str>>; }
function keep(m: &Mutex<Vector<str>>, text: str): void { m.lock().getMut().push(text); }
function hold(h: &Holder, text: str): void { h.m.lock().getMut().push(text); }
function put(g: &mut MutexGuard<str>, text: str): void { g.set(text); }
function a(): void {
    const m = Mutex.new("a");
    { const s = String.from("x"); *m.lock().getMut() = s.asStr(); } //! 's' does not live long enough for this borrow
    println(*m.lock().get());
}
function b(): void {
    const m = Mutex.new("a");
    { const s = String.from("x"); m.lock().set(s.asStr()); } //! 's' does not live long enough for this borrow
    println(*m.lock().get());
}
function c(): void {
    const m = Mutex.new(Vector<str>.new());
    { const s = String.from("x"); let g = m.lock(); g.getMut().push(s.asStr()); } //! 's' does not live long enough for this borrow
    println(m.lock().get().length);
}
function d(): void {
    const m = Mutex.new(Vector<str>.new());
    { const s = String.from("x"); keep(&m, s.asStr()); } //! 's' does not live long enough for this borrow
    println(m.lock().get().length);
}
function e(): void {
    const m = Mutex.new(Vector<str>.new());
    const h = Holder { m: &m };
    { const s = String.from("x"); hold(&h, s.asStr()); } //! 's' does not live long enough for this borrow
    println(m.lock().get().length);
}
function f(): void {
    const m = Mutex.new("a");
    { const s = String.from("x"); let g = m.lock(); put(&mut g, s.asStr()); } //! 's' does not live long enough for this borrow
    println(*m.lock().get());
}
