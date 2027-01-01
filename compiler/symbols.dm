// Interned text. Equal text always has the same number.
export struct Symbols {
    private ids: Map<String, u32>;
    private texts: Vector<String>;

    function new(): Symbols {
        let symbols = Symbols { ids: Map.new(), texts: Vector.new() };
        for (const text of KNOWN) { symbols.add(text); }
        return symbols;
    }

    function add(self: &mut Symbols, text: str): u32 {
        const known = self.ids.get(text);
        if (known != null) { return *known!; }
        const id = self.texts.length as u32;
        self.ids.set(String.from(text), id);
        self.texts.push(String.from(text));
        return id;
    }

    // The number of a text that was added before, or zero.
    function find(self: &Symbols, text: str): u32 {
        return self.ids.get(text) ?? 0;
    }

    // Add all texts to other symbols and return their numbers there.
    function addTo(self: &Symbols, others: &mut Symbols): Vector<u32> {
        let numbers = Vector<u32>.withCapacity(self.texts.length);
        for (const text of &self.texts) { numbers.push(others.add(text)); }
        return numbers;
    }

    function text(self: &Symbols, id: u32): str {
        return self.texts[id as usize].asStr();
    }
}

// Names the compiler refers to. The order matches the constants below.
const KNOWN = [
    "", "self", "Self", "main", "new", "drop", "format", "equals", "compare", "asStr", "asSlice",
    "asMutSlice", "at", "atMut", "next", "length", "pointer", "Some", "None", "Ok", "Err", "Option",
    "Result", "String", "Drop", "Integer", "Float", "Copy", "hash", "std", "_", "Equal", "Ordered",
    "Display", "Iterator", "C", "ThreadSafe", "move", "iterate", "clone", "field", "Future", "FutureContext", "fromStep", "poll", "void", "fail", "finishMain",
    "Simd", "simd", "Range", "Add", "Subtract", "Multiply", "Divide", "Remainder", "Negate", "Scale",
    "add", "subtract", "multiply", "divide", "remainder", "negate", "scale", "set", "is", "Clone",
    "get", "getMut", "Holder", "intoIterator", "once", "nextAsync", "push",
];

export const EMPTY = 0 as u32;
export const SELF = 1 as u32;
export const SELF_TYPE = 2 as u32;
export const MAIN = 3 as u32;
export const NEW = 4 as u32;
export const DROP = 5 as u32;
export const FORMAT = 6 as u32;
export const EQUALS = 7 as u32;
export const COMPARE = 8 as u32;
export const AS_STR = 9 as u32;
export const AS_SLICE = 10 as u32;
export const AS_MUT_SLICE = 11 as u32;
export const AT = 12 as u32;
export const AT_MUT = 13 as u32;
export const NEXT = 14 as u32;
export const LENGTH = 15 as u32;
export const POINTER = 16 as u32;
export const SOME = 17 as u32;
export const NONE = 18 as u32;
export const OK = 19 as u32;
export const ERR = 20 as u32;
export const OPTION = 21 as u32;
export const RESULT = 22 as u32;
export const STRING = 23 as u32;
export const DROP_INTERFACE = 24 as u32;
export const INTEGER = 25 as u32;
export const FLOAT = 26 as u32;
export const COPY = 27 as u32;
export const HASH = 28 as u32;
export const STD = 29 as u32;
export const UNDERSCORE = 30 as u32;
export const EQUAL = 31 as u32;
export const ORDERED = 32 as u32;
export const DISPLAY = 33 as u32;
export const ITERATOR = 34 as u32;
export const C_ABI = 35 as u32;
export const THREAD_SAFE = 36 as u32;
export const MOVE = 37 as u32;
export const ITERATE = 38 as u32;
export const CLONE = 39 as u32;
export const FIELD = 40 as u32;
export const FUTURE = 41 as u32;
export const FUTURE_CONTEXT = 42 as u32;
export const FROM_STEP = 43 as u32;
export const POLL = 44 as u32;
export const VOID_NAME = 45 as u32;
export const FAIL = 46 as u32;
export const FINISH_MAIN = 47 as u32;
export const SIMD = 48 as u32;
export const SIMD_TYPE = 49 as u32;
export const RANGE = 50 as u32;
// Interfaces of operators, and then their methods in the same order.
export const ADD = 51 as u32;
export const NEGATE = 56 as u32;
export const SCALE = 57 as u32;
export const OPERATOR_METHODS = 7 as u32;
export const SET = 65 as u32;
export const IS = 66 as u32;
export const CLONE_INTERFACE = 67 as u32;
export const GET = 68 as u32;
export const GET_MUT = 69 as u32;
export const HOLDER = 70 as u32;
export const INTO_ITERATOR = 71 as u32;
export const NEXT_ASYNC = 73 as u32;
export const ONCE_NAME = 72 as u32;
export const PUSH = 74 as u32;
