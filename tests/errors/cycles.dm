comptime const LEFT = RIGHT; //! the value of this constant depends on itself
comptime const RIGHT = LEFT;

function main(): void {
    println(LEFT);
}
