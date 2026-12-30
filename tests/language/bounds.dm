// Extensions whose parameters only appear in the bounds of others.
interface Holds<T> {
    function held(self: &Self): T;
}

interface Named {
    function label(self: &Self): String;
}

struct Crate implements Holds<i32> {
    value: i32;

    function held(self: &Crate): i32 {
        return self.value;
    }
}

struct Empty {}

extend<V extends Holds<T>, T extends Display> V implements Named {
    function label(self: &V): String {
        return `holds ${self.held()}`;
    }
}

function describe<N extends Named>(item: &N): String {
    return item.label();
}

test "extensions apply through interfaces of other types" {
    assert(describe(&Crate { value: 5 }) == "holds 5");
    const _ = Empty {};
}
