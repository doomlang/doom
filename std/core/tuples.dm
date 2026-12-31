// Tuples compare, hash, and print like their items in order.
import { Clone, Display, Equal, Hashable, Ordered } from "./interfaces.dm";
import { String } from "../string.dm";

export const tupleMarker = 0;

extend<A extends Clone, B extends Clone> (A, B) implements Clone {
    function clone(self: &(A, B)): (A, B) {
        return (copyOf(&self.0), copyOf(&self.1));
    }
}

extend<A extends Equal, B extends Equal> (A, B) implements Equal {
    function equals(self: &(A, B), other: &(A, B)): bool {
        return self.0 == other.0 && self.1 == other.1;
    }
}

extend<A extends Ordered, B extends Ordered> (A, B) implements Ordered {
    function compare(self: &(A, B), other: &(A, B)): i32 {
        const first = self.0.compare(&other.0);
        if (first != 0) { return first; }
        return self.1.compare(&other.1);
    }
}

extend<A extends Hashable, B extends Hashable> (A, B) implements Hashable {
    function hash(self: &(A, B), seed: u64): u64 {
        return self.1.hash(self.0.hash(seed));
    }
}

extend<A extends Display, B extends Display> (A, B) implements Display {
    function format(self: &(A, B), out: &mut String): void {
        out.push("(");
        self.0.format(out);
        out.push(", ");
        self.1.format(out);
        out.push(")");
    }
}

extend<A extends Clone, B extends Clone, C extends Clone> (A, B, C) implements Clone {
    function clone(self: &(A, B, C)): (A, B, C) {
        return (copyOf(&self.0), copyOf(&self.1), copyOf(&self.2));
    }
}

extend<A extends Equal, B extends Equal, C extends Equal> (A, B, C) implements Equal {
    function equals(self: &(A, B, C), other: &(A, B, C)): bool {
        return self.0 == other.0 && self.1 == other.1 && self.2 == other.2;
    }
}

extend<A extends Ordered, B extends Ordered, C extends Ordered> (A, B, C) implements Ordered {
    function compare(self: &(A, B, C), other: &(A, B, C)): i32 {
        const first = self.0.compare(&other.0);
        if (first != 0) { return first; }
        const second = self.1.compare(&other.1);
        if (second != 0) { return second; }
        return self.2.compare(&other.2);
    }
}

extend<A extends Hashable, B extends Hashable, C extends Hashable> (A, B, C) implements Hashable {
    function hash(self: &(A, B, C), seed: u64): u64 {
        return self.2.hash(self.1.hash(self.0.hash(seed)));
    }
}

extend<A extends Display, B extends Display, C extends Display> (A, B, C) implements Display {
    function format(self: &(A, B, C), out: &mut String): void {
        out.push("(");
        self.0.format(out);
        out.push(", ");
        self.1.format(out);
        out.push(", ");
        self.2.format(out);
        out.push(")");
    }
}

extend<A extends Clone, B extends Clone, C extends Clone, D extends Clone> (A, B, C, D) implements Clone {
    function clone(self: &(A, B, C, D)): (A, B, C, D) {
        return (copyOf(&self.0), copyOf(&self.1), copyOf(&self.2), copyOf(&self.3));
    }
}

extend<A extends Equal, B extends Equal, C extends Equal, D extends Equal> (A, B, C, D) implements Equal {
    function equals(self: &(A, B, C, D), other: &(A, B, C, D)): bool {
        return self.0 == other.0 && self.1 == other.1 && self.2 == other.2 && self.3 == other.3;
    }
}

extend<A extends Ordered, B extends Ordered, C extends Ordered, D extends Ordered> (A, B, C, D) implements Ordered {
    function compare(self: &(A, B, C, D), other: &(A, B, C, D)): i32 {
        const first = self.0.compare(&other.0);
        if (first != 0) { return first; }
        const second = self.1.compare(&other.1);
        if (second != 0) { return second; }
        const third = self.2.compare(&other.2);
        if (third != 0) { return third; }
        return self.3.compare(&other.3);
    }
}

extend<A extends Hashable, B extends Hashable, C extends Hashable, D extends Hashable> (A, B, C, D) implements Hashable {
    function hash(self: &(A, B, C, D), seed: u64): u64 {
        return self.3.hash(self.2.hash(self.1.hash(self.0.hash(seed))));
    }
}

extend<A extends Display, B extends Display, C extends Display, D extends Display> (A, B, C, D) implements Display {
    function format(self: &(A, B, C, D), out: &mut String): void {
        out.push("(");
        self.0.format(out);
        out.push(", ");
        self.1.format(out);
        out.push(", ");
        self.2.format(out);
        out.push(", ");
        self.3.format(out);
        out.push(")");
    }
}
