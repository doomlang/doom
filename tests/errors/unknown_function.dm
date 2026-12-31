enum Color {
    Red,
    Green(depth: i32),
}

struct Matcher {
    text: str;

    function parse(text: str): Matcher { return Matcher { text: text }; }
}

extend Matcher {
    function escape(text: str): String { return text.toString(); }
}

function main() {
    const _ = Color.Gren(3); //! Color has no function 'Gren', did you mean 'Green'?
    const _ = Color.Rad; //! Color has no variant 'Rad', did you mean 'Red'?
    const _ = Matcher.new("a"); //! Matcher has no function 'new', it has 'parse', 'escape'
    const _ = Matcher.pars("a"); //! Matcher has no function 'pars', did you mean 'parse'?
    const _ = Vector.create([1]); //! 'Vector' has no function 'create', it has 'new', 'withCapacity', 'of', 'from', 'fromRaw'
    const _ = Map<str, i32>.new().entries(); //! Map<str, i32> has no method 'entries', did you mean 'iterate'?
}
