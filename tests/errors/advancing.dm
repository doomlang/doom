// Iterators that change are not copied in silence.
import { Lines } from "std/core/text";

struct Parser { lines: Lines; }

extend Parser {
    function head(self: &mut Parser): usize { return self.lines.take(2).count(); } //! cannot move Lines out of a reference, write '&mut' before it to take items out of it, or copy it with 'clone()'
}

function main(): void {
    println(Parser { lines: "a".lines() }.head());
    let lines = "a\nb".lines();
    const some = () => lines.take(1).count(); //! cannot move captured Lines out of its scope, a closure can run more than once, copy it with 'clone()'
    println(some());
}
