// A method without its keyword.
struct Counter {
    count: u32;

    increase(self: &mut Counter): void { self.count += 1; } //! write 'function' before the name of a method
}

function main(): void {}
