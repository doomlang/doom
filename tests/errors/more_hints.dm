// Messages that say what to write instead.
import { Rc } from "std/box";

enum Token { Word(text: String), End }
struct Names { items: Vector<String>; shared: Map<String, Rc<String>>; }

extend Names {
    function rank(name: str): usize { return name.length; }
    function size(self: &Names): usize { return self.items.length; }

    function best(self: &Names): usize {
        const first = size(); //! unknown name 'size', write 'self.size'
        return rank("a") + first; //! unknown name 'rank', write 'Names.rank'
    }

    function take(self: &Names): Names {
        const { items, shared } = self;
        const name: String = items[0]; //! cannot move String out of an array element
        const one = shared.get("a").cloned(); //! write 'map((item) => item.share())'
        return Names { items, shared: Map.new() }; //! cannot move Vector<String> out of a reference, pass a copy with 'clone()'
    }
}

function find(values: &Map<String, i32>, name: str): Result<i32, String> {
    return values.get(name) ?? Err("missing".toString()); //! write 'Ok(value ?? return Err(...))'
}

function main(): void {
    const token: Token = End;
    const copy = token.clone(); //! Token does not implement Clone, declare 'enum Token implements Clone'
    const share = (1 > 2) as f64; //! cannot cast bool to f64, write 'condition ? 1.0 : 0.0'
    const byte = "a".bytes()[0];
    if (isSpace(byte)) {} //! unknown name 'isSpace', import it from "std/ascii"
    if (isAlpha(byte)) {} //! unknown name 'isAlpha', use 'isLetter' of std/ascii
    const open: Map<String, Missing> = Map.new(); //! unknown type 'Missing'
}
