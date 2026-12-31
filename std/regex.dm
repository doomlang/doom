// Regular expressions.
//
// The time to search grows with the length of the text times the length of
// the pattern, whatever the pattern is, so patterns from others are safe.
// Therefore there are no back references and no look-around.
//
// Supported are `.`, `[a-z]`, `[^a-z]`, `\d \D \w \W \s \S`, `^ $ \b \B`,
// groups `(a)`, `(?:a)`, and `(?<name>a)`, `a|b`, and the repetitions `* + ?
// {2} {2,} {2,5}`, which take as little as possible with a `?` behind them.
// `(?i)` at the start ignores the case of ASCII letters, `(?m)` lets `^` and
// `$` match at line breaks, and `(?s)` lets `.` match line breaks.
import { Box } from "./box.dm";
import { swap } from "./memory.dm";

const NONE: usize = 0xFFFFFFFF;
// Limits against patterns that need too much memory.
const MAX_CODE: usize = 50000;
// Every state of a search remembers where all groups begin and end.
const MAX_SLOTS: usize = 4000000;
const MAX_DEPTH: u32 = 100;
const FOREVER: u32 = 0xFFFFFFFF;

// Where a pattern is wrong.
export struct RegexError implements Display {
    offset: usize;
    message: str;

    function format(self: &RegexError, out: &mut String): void {
        out.push(`${self.message} at offset ${self.offset}`);
    }
}

// Characters that one position accepts.
struct CharacterSet implements Clone {
    ranges: Vector<(u32, u32)>;
    negated: bool;
    // Answers for ASCII, including the negation.
    low: [bool; 128];

    function new(): CharacterSet {
        return CharacterSet { ranges: Vector.new(), negated: false, low: [false; 128] };
    }

    function add(self: &mut CharacterSet, first: u32, last: u32): void {
        self.ranges.push((first, last));
    }

    function addClass(self: &mut CharacterSet, letter: u8): void {
        match (letter) {
            'd' => { self.ranges.append([('0', '9')]); },
            'w' => { self.ranges.append([('0', '9'), ('A', 'Z'), ('_', '_'), ('a', 'z')]); },
            's' => { self.ranges.append([(9, 13), (' ', ' ')]); },
            'D' => { self.ranges.append([(0, '/'), (':', 0x10FFFF)]); },
            'W' => { self.ranges.append([(0, '/'), (':', '@'), ('[', '^'), ('`', '`'), ('{', 0x10FFFF)]); },
            _ => { self.ranges.append([(0, 8), (14, 31), ('!', 0x10FFFF)]); },
        }
    }

    function finish(self: &mut CharacterSet, ignoreCase: bool): void {
        if (ignoreCase) {
            for (const i of 0..self.ranges.length) {
                const (first, last) = self.ranges[i];
                const cases: [](u32, u32, i64) = [('A', 'Z', 32), ('a', 'z', -32)];
                for (const (from, to, offset) of cases) {
                    const (low, high) = (first.max(*from), last.min(*to));
                    if (low <= high) { self.ranges.push(((low as i64 + *offset) as u32, (high as i64 + *offset) as u32)); }
                }
            }
        }
        self.ranges.sort();
        for (const i of 0..128) { self.low[i] = self.search(i as u32); }
    }

    private function search(self: &CharacterSet, value: u32): bool {
        let found = false;
        for (const (first, last) of &self.ranges) {
            if (*first > value) { break; }
            if (*last >= value) {
                found = true;
                break;
            }
        }
        return found != self.negated;
    }

    function has(self: &CharacterSet, value: u32): bool {
        return value < 128 ? self.low[value] : self.search(value);
    }
}

enum Node {
    Empty,
    Character(value: u32),
    Set(index: u32),
    Edge(kind: Op),
    Group(index: u32, inner: Box<Node>),
    Sequence(items: Vector<Node>),
    Choice(items: Vector<Node>),
    Repeat(inner: Box<Node>, low: u32, high: u32, greedy: bool),
}

enum Op {
    Character, Set, Split, Jump, Save,
    // Positions that are tested without reading a character.
    Start, End, LineStart, LineEnd, Word, NotWord,
    Match,
}

struct Step {
    op: Op;
    // A character, set, target, or slot, and the second choice of `Split`.
    a: u32;
    b: u32;
}

struct Flags {
    ignoreCase: bool;
    lines: bool;
    dotAll: bool;
}

struct Parser {
    text: str;
    at: usize;
    flags: Flags;
    sets: Vector<CharacterSet>;
    names: Vector<String>;
    depth: u32;

    function fail<T>(self: &Parser, message: str): Result<T, RegexError> {
        return Err(RegexError { offset: self.at, message: message });
    }

    function peek(self: &Parser): u8 {
        return self.at < self.text.length ? self.text[self.at] : 0;
    }

    function take(self: &mut Parser, wanted: str): bool {
        if (!self.text[self.at..].startsWith(wanted)) { return false; }
        self.at += wanted.length;
        return true;
    }

    // The next character, which can consist of several bytes.
    function character(self: &mut Parser): u32 {
        const start = self.at;
        self.at += 1;
        while (self.at < self.text.length && (self.text[self.at] & 0xC0) == 0x80) { self.at += 1; }
        return self.text[start..self.at].chars().next()!;
    }

    function start(self: &mut Parser): Result<Node, RegexError> {
        while (self.text[self.at..].startsWith("(?") && self.text.length > self.at + 2 && "ims".bytes().contains(&self.text[self.at + 2])) {
            self.at += 2;
            while (!self.take(")")) {
                match (self.peek()) {
                    'i' => { self.flags.ignoreCase = true; },
                    'm' => { self.flags.lines = true; },
                    's' => { self.flags.dotAll = true; },
                    _ => { return self.fail("unknown flag"); },
                }
                self.at += 1;
            }
        }
        const node = self.choice()?;
        return self.at < self.text.length ? self.fail("unmatched ')'") : Ok(node);
    }

    function choice(self: &mut Parser): Result<Node, RegexError> {
        self.depth += 1;
        if (self.depth > MAX_DEPTH) { return self.fail("too many nested groups"); }
        let items = Vector<Node>.new();
        while (true) {
            items.push(self.sequence()?);
            if (!self.take("|")) { break; }
        }
        self.depth -= 1;
        return Ok(items.length == 1 ? items.pop()! : Node.Choice(items));
    }

    function sequence(self: &mut Parser): Result<Node, RegexError> {
        let items = Vector<Node>.new();
        while (self.at < self.text.length && self.peek() != '|' && self.peek() != ')') {
            const item = self.atom()?;
            items.push(self.repeated(item)?);
        }
        return Ok(items.isEmpty() ? Node.Empty : items.length == 1 ? items.pop()! : Node.Sequence(items));
    }

    function repeated(self: &mut Parser, item: Node): Result<Node, RegexError> {
        let node = item;
        let count = 0;
        while (true) {
            const start = self.at;
            let (low, high) = (0 as u32, FOREVER);
            if (self.take("+")) {
                low = 1;
            } else if (self.take("?")) {
                high = 1;
            } else if (self.take("{")) {
                low = self.number()?;
                high = low;
                if (self.take(",")) { high = self.peek() == '}' ? FOREVER : self.number()?; }
                if (!self.take("}")) { return self.fail("expected '}'"); }
                if (high < low) { return self.fail("the first number is larger than the second"); }
            } else if (!self.take("*")) {
                return Ok(node);
            }
            count += 1;
            if (count > 1) {
                self.at = start;
                return self.fail("nothing to repeat");
            }
            const greedy = !self.take("?");
            node = Node.Repeat(Box.new(node), low, high, greedy);
        }
        return Ok(node);
    }

    function number(self: &mut Parser): Result<u32, RegexError> {
        const start = self.at;
        while (self.peek() >= '0' && self.peek() <= '9') { self.at += 1; }
        const value = self.text[start..self.at].parseU64();
        if (value == null || value! > 1000) { return self.fail("expected a number up to 1000"); }
        return Ok(value! as u32);
    }

    function set(self: &mut Parser, set: CharacterSet): Node {
        let own = set;
        own.finish(self.flags.ignoreCase);
        self.sets.push(own);
        return Node.Set(self.sets.length as u32 - 1);
    }

    function literal(self: &mut Parser, value: u32): Node {
        const isLetter = value >= 'a' && value <= 'z' || value >= 'A' && value <= 'Z';
        if (!self.flags.ignoreCase || !isLetter) { return Node.Character(value); }
        let set = CharacterSet.new();
        set.add(value, value);
        return self.set(set);
    }

    function atom(self: &mut Parser): Result<Node, RegexError> {
        match (self.peek()) {
            '(' => { return self.group(); },
            '[' => { return self.brackets(); },
            '.' => {
                self.at += 1;
                let set = CharacterSet.new();
                if (!self.flags.dotAll) { set.add('\n', '\n'); }
                set.negated = true;
                return Ok(self.set(set));
            },
            '^' => {
                self.at += 1;
                return Ok(Node.Edge(self.flags.lines ? Op.LineStart : Op.Start));
            },
            '$' => {
                self.at += 1;
                return Ok(Node.Edge(self.flags.lines ? Op.LineEnd : Op.End));
            },
            '*' | '+' | '?' | '{' => { return self.fail("nothing to repeat"); },
            '\\' => {
                const letter = self.at + 1 < self.text.length ? self.text[self.at + 1] : 0 as u8;
                if (letter == 'b' || letter == 'B') {
                    self.at += 2;
                    return Ok(Node.Edge(letter == 'b' ? Op.Word : Op.NotWord));
                }
                if ("dDwWsS".bytes().contains(&letter)) {
                    self.at += 2;
                    let set = CharacterSet.new();
                    set.addClass(letter);
                    return Ok(self.set(set));
                }
                const value = self.escape()?;
                return Ok(self.literal(value));
            },
            _ => {
                const value = self.character();
                return Ok(self.literal(value));
            },
        }
    }

    function escape(self: &mut Parser): Result<u32, RegexError> {
        self.at += 1;
        const letter = self.peek();
        const isWord = letter >= 'a' && letter <= 'z' || letter >= 'A' && letter <= 'Z' || letter >= '0' && letter <= '9';
        if (!isWord) { return self.at < self.text.length ? Ok(self.character()) : self.fail("nothing after '\\'"); }
        const simple: u32 | null = match (letter) {
            'n' => Some('\n'),
            't' => Some('\t'),
            'r' => Some('\r'),
            'f' => Some(12),
            'v' => Some(11),
            '0' => Some(0),
            _ => null,
        };
        if (simple != null) {
            self.at += 1;
            return Ok(simple!);
        }
        if (letter == 'x' || letter == 'u') {
            // `\x41`, `\u0041`, or `\u{1F600}`.
            self.at += 1;
            const braces = letter == 'u' && self.take("{");
            const rest = self.text[self.at..];
            const length = braces ? rest.indexOf("}") ?? 0 : letter == 'x' ? 2 : 4;
            const value = length > 0 && length <= rest.length && rest.bytes()[..length].every((byte) => *byte < 128)
                ? rest[..length].parseU64Base(16) : null;
            if (value == null || value! > 0x10FFFF) { return self.fail("malformed escape"); }
            self.at += braces ? length + 1 : length;
            return Ok(value! as u32);
        }
        return self.fail("unknown escape");
    }

    function group(self: &mut Parser): Result<Node, RegexError> {
        self.at += 1;
        let index: u32 | null = null;
        if (!self.take("?:")) {
            let name = String.new();
            if (self.take("?<") || self.take("?P<")) {
                const end = self.text[self.at..].indexOf(">") ?? 0;
                const written = self.text[self.at..self.at + end];
                const isName = end > 0 && written.bytes().every((byte) => isWordByte(*byte));
                if (!isName || self.names.contains(&written.toString())) { return self.fail("expected a new name"); }
                name = written.toString();
                self.at += end + 1;
            } else if (self.peek() == '?') {
                return self.fail("unsupported group");
            }
            self.names.push(name);
            index = self.names.length as u32 - 1;
        }
        const inner = self.choice()?;
        if (!self.take(")")) { return self.fail("expected ')'"); }
        return Ok(index == null ? inner : Node.Group(index!, Box.new(inner)));
    }

    function brackets(self: &mut Parser): Result<Node, RegexError> {
        self.at += 1;
        let set = CharacterSet.new();
        set.negated = self.take("^");
        let isFirst = true;
        while (isFirst || self.peek() != ']') {
            if (self.at >= self.text.length) { return self.fail("expected ']'"); }
            isFirst = false;
            const next = self.at + 1 < self.text.length ? self.text[self.at + 1] : 0 as u8;
            if (self.peek() == '\\' && "dDwWsS".bytes().contains(&next)) {
                set.addClass(next);
                self.at += 2;
                continue;
            }
            const first = self.member()?;
            const isRange = self.peek() == '-' && self.at + 1 < self.text.length && self.text[self.at + 1] != ']';
            let last = first;
            if (isRange) {
                self.at += 1;
                last = self.member()?;
                if (last < first) { return self.fail("the range is reversed"); }
            }
            set.add(first, last);
        }
        self.at += 1;
        return Ok(self.set(set));
    }

    function member(self: &mut Parser): Result<u32, RegexError> {
        if (self.at >= self.text.length) { return self.fail("expected ']'"); }
        return self.peek() == '\\' ? self.escape() : Ok(self.character());
    }
}

function isWordByte(byte: u8): bool {
    return byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z' || byte >= '0' && byte <= '9' || byte == '_';
}

// Append the steps of a node. Returns false when there are too many.
function compile(node: &Node, code: &mut Vector<Step>): bool {
    if (code.length > MAX_CODE) { return false; }
    match (node) {
        Empty => {},
        Character(value) => { code.push(Step { op: Op.Character, a: *value, b: 0 }); },
        Set(index) => { code.push(Step { op: Op.Set, a: *index, b: 0 }); },
        Edge(kind) => { code.push(Step { op: *kind, a: 0, b: 0 }); },
        Group(index, inner) => {
            code.push(Step { op: Op.Save, a: *index * 2, b: 0 });
            if (!compile(inner.get(), code)) { return false; }
            code.push(Step { op: Op.Save, a: *index * 2 + 1, b: 0 });
        },
        Sequence(items) => { for (const item of items) { if (!compile(item, code)) { return false; } } },
        Choice(items) => {
            let ends = Vector<usize>.new();
            for (const i of 0..items.length) {
                const isLast = i + 1 == items.length;
                const split = code.length;
                if (!isLast) { code.push(Step { op: Op.Split, a: split as u32 + 1, b: 0 }); }
                if (!compile(&items[i], code)) { return false; }
                if (isLast) { break; }
                ends.push(code.length);
                code.push(Step { op: Op.Jump, a: 0, b: 0 });
                code[split].b = code.length as u32;
            }
            for (const at of &ends) { code[*at].a = code.length as u32; }
        },
        Repeat(inner, low, high, greedy) => {
            for (const i of 0..*low) {
                const start = code.length;
                if (!compile(inner.get(), code)) { return false; }
                // Nothing stays nothing, however often it is repeated. Nested
                // repetitions of it would never reach the limit.
                if (i == 0 && code.length == start) { return true; }
            }
            if (*high == FOREVER) {
                const split = code.length;
                code.push(Step { op: Op.Split, a: 0, b: 0 });
                if (!compile(inner.get(), code)) { return false; }
                code.push(Step { op: Op.Jump, a: split as u32, b: 0 });
                finishSplit(code, split, *greedy);
                return true;
            }
            let splits = Vector<usize>.new();
            for (const _ of *low..*high) {
                splits.push(code.length);
                code.push(Step { op: Op.Split, a: 0, b: 0 });
                if (!compile(inner.get(), code)) { return false; }
            }
            for (const split of &splits) { finishSplit(code, *split, *greedy); }
        },
    }
    return code.length <= MAX_CODE;
}

// Choose between the next step and the end of the code.
function finishSplit(code: &mut Vector<Step>, split: usize, greedy: bool): void {
    const (next, end) = (split as u32 + 1, code.length as u32);
    code[split].a = greedy ? next : end;
    code[split].b = greedy ? end : next;
}

// A part of a text that a pattern matched.
export struct Match {
    private text: str;
    // Start and end of the match and of each group.
    private slots: Vector<usize>;

    function start(self: &Match): usize {
        return self.slots[0];
    }

    function end(self: &Match): usize {
        return self.slots[1];
    }

    function value(self: &Match): str {
        return self.text[self.slots[0]..self.slots[1]];
    }

    // The text of a group, counted from 1 by opening parentheses. Null when
    // the match did not need the group.
    function group(self: &Match, index: usize): str | null {
        if (index * 2 + 1 >= self.slots.length || self.slots[index * 2 + 1] == NONE) { return null; }
        return self.text[self.slots[index * 2]..self.slots[index * 2 + 1]];
    }
}

// States of the search at one position, in order of preference.
struct Threads {
    states: Vector<u32>;
    // Mark of the position at which each state was added last.
    seen: Vector<usize>;
    // Slots of each state.
    slots: Vector<usize>;

    function new(states: usize, slots: usize): Threads {
        let threads = Threads { states: Vector.new(), seen: Vector.new(), slots: Vector.new() };
        threads.seen.resize(states, 0);
        threads.slots.resize(states * slots, NONE);
        return threads;
    }
}

// Memory of a search, which the next search can use again.
struct Scratch {
    current: Threads;
    next: Threads;
    slots: Vector<usize>;
    stack: Vector<(u32, usize)>;
    // Marks up to this one belong to earlier searches.
    marks: usize;

    function new(states: usize, slots: usize): Scratch {
        let scratch = Scratch {
            current: Threads.new(states, slots), next: Threads.new(states, slots), slots: Vector.new(), stack: Vector.new(), marks: 0,
        };
        scratch.slots.resize(slots, NONE);
        return scratch;
    }
}

// A compiled pattern. Threads can share it.
export struct Regex {
    private code: Vector<Step>;
    private sets: Vector<CharacterSet>;
    private names: Vector<String>;
    // Bytes that a match can begin with, unless it can be empty.
    private first: [bool; 256];
    private anywhere: bool;

    function parse(pattern: str): Result<Regex, RegexError> {
        let parser = Parser {
            text: pattern, at: 0, flags: Flags { ignoreCase: false, lines: false, dotAll: false }, sets: Vector.new(),
            names: Vector.from([String.new()]), depth: 0,
        };
        const node = parser.start()?;
        let code = Vector<Step>.new();
        const whole = Node.Group(0, Box.new(node));
        const fits = compile(&whole, &mut code) && code.length * parser.names.length * 2 <= MAX_SLOTS;
        if (!fits) { return Err(RegexError { offset: 0, message: "the pattern is too large" }); }
        code.push(Step { op: Op.Match, a: 0, b: 0 });
        let regex = Regex { code: code, sets: parser.sets, names: parser.names, first: [false; 256], anywhere: false };
        regex.findFirst();
        return Ok(regex);
    }

    // Text that matches itself inside of a pattern.
    function escape(text: str): String {
        let out = String.new();
        for (const char of text.chars()) {
            if (char < 128 && "\\^$.|?*+()[]{}".bytes().contains(&(char as u8))) { out.push("\\"); }
            out.pushChar(char);
        }
        return out;
    }

    // Collect the bytes that can begin a match.
    private function findFirst(self: &mut Regex): void {
        let pending = Vector<u32>.from([0]);
        let seen = Vector<bool>.new();
        seen.resize(self.code.length, false);
        while (true) {
            const next = pending.pop();
            if (next == null) { return; }
            const at = next!;
            if (seen[at]) { continue; }
            seen[at] = true;
            const step = self.code[at];
            match (step.op) {
                Character => {
                    // The first byte of a longer character is enough.
                    if (step.a < 128) { self.first[step.a] = true; } else { self.addLead(step.a, step.a); }
                },
                Set => {
                    for (const byte of 0..128) { if (self.sets[step.a].low[byte]) { self.first[byte] = true; } }
                    self.addLead(128, 0x10FFFF);
                },
                Split => {
                    pending.push(step.a);
                    pending.push(step.b);
                },
                Jump => { pending.push(step.a); },
                Match => {
                    self.anywhere = true;
                    return;
                },
                _ => { pending.push(at + 1); },
            }
        }
    }

    private function addLead(self: &mut Regex, low: u32, high: u32): void {
        const lead = (value: u32): u32 => value < 0x800 ? 0xC0 | value >> 6 : value < 0x10000 ? 0xE0 | value >> 12 : 0xF0 | value >> 18;
        for (const byte of lead(low)..lead(high) + 1) { self.first[byte] = true; }
    }

    // Whether the pattern matches somewhere in a text.
    function matches(self: &Regex, text: str): bool {
        return self.search(text, 0, &mut Scratch.new(self.code.length, 0)) != null;
    }

    // The first match.
    function find(self: &Regex, text: str): Match | null {
        return self.findFrom(text, 0);
    }

    // The first match that begins at an offset or later.
    function findFrom(self: &Regex, text: str, start: usize): Match | null {
        return self.findWith(text, start, &mut self.scratch());
    }

    private function scratch(self: &Regex): Scratch {
        return Scratch.new(self.code.length, self.names.length * 2);
    }

    private function findWith(self: &Regex, text: str, start: usize, scratch: &mut Scratch): Match | null {
        const slots = self.search(text, start, scratch);
        return slots == null ? null : Some(Match { text: text, slots: slots! });
    }

    // All matches that do not overlap.
    function findAll(self: &Regex, text: str): Matches {
        return Matches { regex: self, text: text, at: 0, last: NONE, scratch: self.scratch() };
    }

    // Number of groups, without the whole match.
    function groupCount(self: &Regex): usize {
        return self.names.length - 1;
    }

    // Number of a named group, for `Match.group`.
    function groupIndex(self: &Regex, name: str): usize | null {
        return name.isEmpty() ? null : self.names.findIndex((known) => known.asStr() == name);
    }

    // Replace every match. In the replacement, `$1` and `${name}` stand for
    // groups, `$0` for the match, and `$$` for a dollar sign.
    function replaceAll(self: &Regex, text: str, replacement: str): String {
        return self.replaceWith(text, (found) => self.expand(found, replacement));
    }

    // Replace every match by the result of a function.
    function replaceWith(self: &Regex, text: str, change: (&Match) => String): String {
        let out = String.new();
        let copied: usize = 0;
        for (const found of self.findAll(text)) {
            out.push(text[copied..found.start()]);
            out.push(&change(&found));
            copied = found.end();
        }
        out.push(text[copied..]);
        return out;
    }

    private function expand(self: &Regex, found: &Match, replacement: str): String {
        let out = String.new();
        let rest = replacement;
        while (true) {
            const at = rest.indexOf("$");
            if (at == null) { break; }
            out.push(rest[..at!]);
            rest = rest[at! + 1..];
            if (rest.startsWith("$")) {
                out.push("$");
                rest = rest[1..];
                continue;
            }
            const inBraces = rest.startsWith("{");
            if (inBraces) { rest = rest[1..]; }
            const length = rest.bytes().findIndex((byte) => inBraces ? *byte == '}' : *byte < '0' || *byte > '9') ?? rest.length;
            const name = rest[..length];
            const index = name.parseU64().map((number) => number as usize) ?? self.groupIndex(name);
            if (index != null) { out.push(found.group(index!) ?? ""); }
            rest = rest[(length + (inBraces ? 1 : 0)).min(rest.length)..];
        }
        out.push(rest);
        return out;
    }

    // The pieces between matches.
    function split(self: &Regex, text: str): Vector<str> {
        let out = Vector<str>.new();
        let start: usize = 0;
        for (const found of self.findAll(text)) {
            if (found.end() == found.start() && (found.start() == 0 || found.start() == text.length)) { continue; }
            out.push(text[start..found.start()]);
            start = found.end();
        }
        out.push(text[start..]);
        return out;
    }

    // Follow all ways through the pattern at once, one character at a time.
    private function search(self: &Regex, text: str, from: usize, scratch: &mut Scratch): Vector<usize> | null {
        const bytes = text.bytes();
        const slotCount = scratch.slots.length;
        // Every position of every search has its own mark.
        const base = scratch.marks + 1;
        scratch.marks += bytes.length + 2;
        scratch.current.states.clear();
        scratch.next.states.clear();
        let best: Vector<usize> | null = null;
        let at = from;
        while (true) {
            if (scratch.current.states.isEmpty()) {
                if (best != null) { return best; }
                if (!self.anywhere) { while (at < bytes.length && !self.first[bytes[at]]) { at += 1; } }
            }
            if (best == null) {
                scratch.slots.fill(NONE);
                self.follow(&mut scratch.current, 0, bytes, at, base, &mut scratch.slots, &mut scratch.stack);
            }
            if (scratch.current.states.isEmpty() && at >= bytes.length) { return best; }
            let (value, width) = (0xFFFFFFFF as u32, 1 as usize);
            if (at < bytes.length) {
                value = bytes[at] as u32;
                if (value >= 128) {
                    width = value >= 0xF0 ? 4 : value >= 0xE0 ? 3 : 2;
                    value = value & (0x7F >> width);
                    for (const i of 1..width) { value = value << 6 | (bytes[at + i] & 0x3F) as u32; }
                }
            }
            for (const i of 0..scratch.current.states.length) {
                const state = scratch.current.states[i];
                const step = self.code[state];
                if (step.op == Op.Match) {
                    // Later states are less preferred than this match.
                    best = Vector.from(scratch.current.slots[state as usize * slotCount..(state as usize + 1) * slotCount]);
                    if (slotCount == 0) { return best; }
                    break;
                }
                const accepts = step.op == Op.Character ? step.a == value : value != 0xFFFFFFFF && self.sets[step.a].has(value);
                if (!accepts) { continue; }
                for (const n of 0..slotCount) { scratch.slots[n] = scratch.current.slots[state as usize * slotCount + n]; }
                self.follow(&mut scratch.next, state + 1, bytes, at + width, base, &mut scratch.slots, &mut scratch.stack);
            }
            if (at >= bytes.length) { return best; }
            at += width;
            swap(&mut scratch.current, &mut scratch.next);
            scratch.next.states.clear();
        }
    }

    // Add a state and everything it reaches without reading a character. The
    // stack holds states to visit, and slots to restore after them.
    private function follow(
        self: &Regex, threads: &mut Threads, start: u32, bytes: []u8, at: usize, base: usize, slots: &mut Vector<usize>,
        stack: &mut Vector<(u32, usize)>,
    ): void {
        const mark = base + at;
        stack.push((start, NONE));
        while (true) {
            const entry = stack.pop();
            if (entry == null) { return; }
            const (first, restored) = entry!;
            if (first >= RESTORE) {
                slots[first - RESTORE] = restored;
                continue;
            }
            let state = first;
            while (threads.seen[state] != mark) {
                threads.seen[state] = mark;
                const step = self.code[state];
                match (step.op) {
                    Jump => { state = step.a; },
                    Split => {
                        stack.push((step.b, NONE));
                        state = step.a;
                    },
                    Save => {
                        if (step.a as usize < slots.length) {
                            stack.push((RESTORE + step.a, slots[step.a]));
                            slots[step.a] = at;
                        }
                        state += 1;
                    },
                    Character | Set | Match => {
                        threads.states.push(state);
                        const base = state as usize * slots.length;
                        for (const n of 0..slots.length) { threads.slots[base + n] = slots[n]; }
                        break;
                    },
                    _ => {
                        if (!holds(step.op, bytes, at)) { break; }
                        state += 1;
                    },
                }
            }
        }
    }
}

// Entries of the stack above this number restore a slot.
const RESTORE: u32 = 0x80000000;

// Whether a position is at an edge.
function holds(edge: Op, bytes: []u8, at: usize): bool {
    const before = at > 0 && isWordByte(bytes[at - 1]);
    const after = at < bytes.length && isWordByte(bytes[at]);
    return match (edge) {
        Start => at == 0,
        End => at == bytes.length,
        LineStart => at == 0 || bytes[at - 1] == '\n',
        LineEnd => at == bytes.length || bytes[at] == '\n',
        Word => before != after,
        _ => before == after,
    };
}

export struct Matches implements Iterator<Match> {
    private regex: &Regex;
    private text: str;
    private at: usize;
    // End of the last match.
    private last: usize;
    private scratch: Scratch;

    function next(self: &mut Matches): Match | null {
        while (self.at <= self.text.length) {
            const found = self.regex.findWith(self.text, self.at, &mut self.scratch);
            if (found == null) {
                self.at = self.text.length + 1;
                return null;
            }
            const (start, end) = (found!.start(), found!.end());
            self.at = end;
            if (start == end) {
                // Continue behind the next character.
                self.at += 1;
                while (self.at < self.text.length && (self.text[self.at] & 0xC0) == 0x80) { self.at += 1; }
                // An empty match right after another one is part of it.
                if (start == self.last) { continue; }
            }
            self.last = end;
            return found;
        }
        return null;
    }
}
