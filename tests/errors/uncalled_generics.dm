// Generic code is checked even if nothing calls it, as far as it is wrong for
// every type.
function largest<T extends Ordered>(list: []T): (&T) | null {
    let best = list.first() ?? return null;
    for (const item of list) {
        if (item > best) { best = itm; } //! unknown name 'itm'
    }
    return best;
}

struct Stack<T> {
    items: Vector<T>;

    function push(self: &mut Stack<T>, item: T): void {
        self.itms.push(item); //! Stack<T> has no field 'itms'
    }

    function size(self: &Stack<T>): usize {
        return "three"; //! expected usize, found
    }

    function text(self: &Stack<T>): String {
        return self.items; //! expected String, found
    }
}

enum Tree<K, V> {
    Leaf,
    Entry(key: K, value: V),

    function count(self: &Tree<K, V>): i32 {
        return match (self) { Leaf => 0, Entry(key, _) => missing(key) }; //! unknown name 'missing'
    }
}

extend<T, const N: usize> [T; N] {
    function half(self: &[T; N]): usize { return N / "2"; } //! str
}

function twice<F extends (i32) => i32>(change: F): i32 {
    return change(1) + unknown; //! unknown name 'unknown'
}

function main() {}
