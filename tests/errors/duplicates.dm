struct Item {
    id: i32;

    function show(self: &Item): i32 {
        return self.id;
    }
}

extend Item {
    function show(self: &Item): i32 { //! this type already has a method 'show'
        return 0;
    }
}

struct Pair<T> {
    left: T;
}

extend<T> Pair<T> {
    function first(self: &Pair<T>): &T {
        return &self.left;
    }
}

extend<U> Pair<U> {
    function first(self: &Pair<U>): &U { //! this type already has a method 'first'
        return &self.left;
    }
}

extend Pair<i32> {
    function twice(self: &Pair<i32>): i32 {
        return self.left * 2;
    }
}

extend Pair<u8> {
    function twice(self: &Pair<u8>): u8 {
        return self.left * 2;
    }
}

function main(): void {
    outer: while (true) {
        break inner; //! no loop around this statement is labeled 'inner'
    }
    println(Item { id: 1 }.show());
}

enum Numbers {
    One = 1,
    Two,
    Three = 2, //! this case has the same number as 'Two'
}
function twice(pair: (i32, i32)): i32 {
    return match (pair) {
        (same, same) => same, //! 'same' is declared more than once
    };
}
