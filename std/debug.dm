// Text for values of any type, for debugging. Structs show their fields, and
// containers show what they hold.
import { typeName, variantName, visitFields } from "./reflect.dm";
import { Set } from "./set.dm";
import { Deque } from "./deque.dm";

// Everything has a debug form, so no type has to declare this interface.
export interface Debug {
    function debug(self: &Self, out: &mut String): void;
}

// Write a list between brackets.
function list<T>(items: []T, out: &mut String): void {
    out.push("[");
    for (const i of 0..items.length) {
        if (i > 0) { out.push(", "); }
        items[i].debug(out);
    }
    out.push("]");
}

extend<T extends Integer> T implements Debug { function debug(self: &T, out: &mut String): void { out.push(`${*self}`); } }
extend<T extends Float> T implements Debug { function debug(self: &T, out: &mut String): void { out.push(`${*self}`); } }
extend bool implements Debug { function debug(self: &bool, out: &mut String): void { out.push(*self ? "true" : "false"); } }

extend str implements Debug {
    function debug(self: &str, out: &mut String): void {
        out.push("\"");
        for (const char of self.chars()) {
            match (char) {
                '"' => out.push("\\\""),
                '\\' => out.push("\\\\"),
                '\n' => out.push("\\n"),
                '\r' => out.push("\\r"),
                '\t' => out.push("\\t"),
                _ => out.pushChar(char),
            }
        }
        out.push("\"");
    }
}

extend String implements Debug { function debug(self: &String, out: &mut String): void { self.asStr().debug(out); } }
extend<T> []T implements Debug { function debug(self: &[]T, out: &mut String): void { list(*self, out); } }
extend<T> Vector<T> implements Debug { function debug(self: &Vector<T>, out: &mut String): void { list(self.asSlice(), out); } }

extend<T> Deque<T> implements Debug {
    function debug(self: &Deque<T>, out: &mut String): void {
        out.push("[");
        for (const i of 0..self.length) {
            if (i > 0) { out.push(", "); }
            self.at(i).debug(out);
        }
        out.push("]");
    }
}

extend<K, V> Map<K, V> implements Debug {
    function debug(self: &Map<K, V>, out: &mut String): void {
        out.push("{");
        let isFirst = true;
        for (const (key, value) of self) {
            out.push(isFirst ? " " : ", ");
            isFirst = false;
            key.debug(out);
            out.push(": ");
            value.debug(out);
        }
        out.push(isFirst ? "}" : " }");
    }
}

extend<T> Set<T> implements Debug {
    function debug(self: &Set<T>, out: &mut String): void {
        out.push("{");
        let isFirst = true;
        for (const value of self.iterate()) {
            out.push(isFirst ? " " : ", ");
            isFirst = false;
            value.debug(out);
        }
        out.push(isFirst ? "}" : " }");
    }
}

extend<T> &T implements Debug { function debug(self: &(&T), out: &mut String): void { (**self).debug(out); } }
extend<T> &mut T implements Debug { function debug(self: &(&mut T), out: &mut String): void { (**self).debug(out); } }

extend<T> Option<T> implements Debug {
    function debug(self: &Option<T>, out: &mut String): void {
        match (self) {
            Some(value) => value.debug(out),
            None => out.push("null"),
        }
    }
}

struct FieldPrinter {
    out: &mut String;
    // The name of the type or variant.
    title: str;
    // What stands before and behind the fields.
    open: str;
    close: str;
    named: bool;
    count: usize;

    function field<T>(self: &mut FieldPrinter, name: str, value: &T): void {
        // The elements of an array.
        if (name.isEmpty()) {
            self.title = "";
            return value.debug(self.out);
        }
        if (self.count == 0) { self.out.push(self.title); }
        self.out.push(self.count == 0 ? self.open : ", ");
        self.count += 1;
        if (self.named) { self.out.push(`${name}: `); }
        value.debug(self.out);
    }
}

// All other types.
extend<T> T implements Debug {
    function debug(self: &T, out: &mut String): void {
        const variant = variantName(self);
        const name = typeName<T>();
        const isTuple = name.startsWith("(") && name.endsWith(")");
        const named = variant.isEmpty() && !isTuple;
        let printer = FieldPrinter {
            out: out, title: isTuple ? "" : variant.isEmpty() ? name : variant,
            open: named ? " { " : "(", close: named ? " }" : ")", named: named, count: 0,
        };
        visitFields(self, &mut printer);
        printer.out.push(printer.count == 0 ? printer.title : printer.close);
    }
}

// Describe a value.
export function inspect<T>(value: &T): String {
    let out = String.new();
    value.debug(&mut out);
    return out;
}
