// Loops that change what they only read.
struct Counter { value: i32 = 0; function raise(self: &mut Counter): void { self.value += 1; } }
struct Group { counters: Vector<Counter>; }

function main(): void {
    let counters = [Counter {}, Counter {}];
    for (const counter of counters) { counter.raise(); } //! cannot change data behind &Counter, loop over '&mut counters' instead
    for (const counter of &counters) { counter.value = 1; } //! cannot change data behind &Counter, loop over '&mut counters' instead
    let group = Group { counters: Vector.new() };
    for (const counter of group.counters) { counter.raise(); } //! cannot change data behind &Counter, loop over '&mut group.counters' instead
}
