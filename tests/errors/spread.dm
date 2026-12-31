// Struct literals that take fields from another value.
import { Requirement } from "std/semver";

struct Named { name: String; count: i32; }
struct Guard {
    name: String;
    count: i32;
    function drop(self: &mut Guard): void { self.count = 0; }
}

function borrowed(named: &Named): Named {
    return Named { ...named, count: 1 }; //! cannot move String out of a reference
}

function main(): void {
    const first = Named { name: "a".toString(), count: 1 };
    const second = Named { ...first, count: 2 };
    println(second.count);
    const other = Named { ...5 }; //! expected Named, found i32
    const guard = Guard { name: "b".toString(), count: 1 };
    const next = Guard { ...guard, count: 2 }; //! cannot move a field out of Guard because it has a 'drop' method
    const wanted = Requirement { ...Requirement.parse("1")! }; //! field 'text' is private
    const twice = Named { ...second, count: 1, count: 2 }; //! field 'count' is set more than once
}
