import { Regex } from "std/regex";
import { Duration, Instant } from "std/time";

// The match and its groups, separated by commas.
function found(pattern: str, text: str): String {
    const regex = Regex.parse(pattern)!;
    const result = regex.find(text);
    if (result == null) { return String.from("none"); }
    let out = result!.value().toString();
    let index: usize = 1;
    while (index < 9) {
        const group = result!.group(index);
        if (group != null) { out.push(`,${group!}`); } else if (index <= regex.groupCount()) { out.push(",-"); }
        index += 1;
    }
    return out;
}

test "matches" {
    const cases = [
        ("abc", "xabcx", "abc"), ("a.c", "a\nc abc", "abc"), ("(?s)a.c", "a\nc", "a\nc"), ("a*", "baaa", ""), ("a+", "baaa", "aaa"),
        ("a+?", "baaa", "a"), ("a|ab", "ab", "a"), ("(a|ab)(c|bcd)", "abcd", "abcd,a,bcd"), ("(a+)(b+)?", "aac", "aa,aa,-"),
        ("^b", "ab", "none"), ("(?m)^b", "a\nb", "b"), ("a$", "ab", "none"), ("(?m)a$", "a\nb", "a"), ("\\bcat\\b", "concat cat", "cat"),
        ("\\Bcat", "cat concat", "cat"), ("[a-c]+", "xxabcabx", "abcab"), ("[^a-c]+", "abxyzc", "xyz"), ("[]a]+", "x]a]", "]a]"),
        ("[a-]+", "b-a-", "-a-"), ("\\d{2,3}", "1 1234", "123"), ("\\d{2}", "1 1234", "12"), ("a{2,}", "a aaaa", "aaaa"),
        ("(?i)HeLLo", "say hello", "hello"), ("(?i)[a-f]+", "xxABCDEFG", "ABCDEF"), ("(\\w+)@(\\w+)\\.com", "me: joe@mail.com", "joe@mail.com,joe,mail"),
        ("ü+", "grüün", "üü"), ("[ä-ü]+", "xöäx", "öä"), (".", "😀", "😀"), ("\\u{1F600}", "a😀", "😀"), ("\\x41\\t", "A\t", "A\t"),
        ("(a*)*", "aa", "aa,aa"), ("(a*)+b", "aab", "aab,aa"), ("(?:ab)+", "xababa", "abab"), ("", "abc", ""), ("a||b", "b", ""),
        ("(?:a(b)?)+", "aba", "aba,b"), ("\\$\\(", "$(", "$("), ("x*y?z", "xxz", "xxz"), ("\\S+", "  two words", "two"), ("[\\d_]+", "a1_2", "1_2"),
    ];
    for (const (pattern, text, wanted) of cases) { assert(found(pattern, text) == *wanted, `${pattern} in ${text}: ${found(pattern, text)}`); }
}

test "all matches" {
    const words = Regex.parse("[a-z]+")!;
    assert(words.findAll("one, two; three").map((found) => found.value()).collect() == ["one", "two", "three"]);
    assert(Regex.parse("a*")!.findAll("baac").map((found) => (found.start(), found.end())).collect() == [(0, 0), (1, 3), (4, 4)]);
    assert(Regex.parse("\\s*,\\s*")!.split("a , b,c").asSlice() == ["a", "b", "c"]);
    assert(Regex.parse("")!.split("äb").asSlice() == ["ä", "b"]);
    const date = Regex.parse("(?<year>\\d{4})-(?<month>\\d\\d)")!;
    assert(date.replaceAll("on 2026-12 and 2027-01", "${month}/$1$$") == "on 12/2026$ and 01/2027$");
    assert(date.groupIndex("month") == 2 && date.groupIndex("day") == null);
    assert(words.replaceWith("ab c", (found) => `${found.value().length}`) == "2 1");
    assert(Regex.parse(&Regex.escape("1+1=2?"))!.matches("is 1+1=2?") && !words.matches("123"));
}

test "wrong patterns" {
    const cases = [
        ("(a", 2), ("a)", 1), ("*a", 0), ("a**", 2), ("[a", 2), ("a{3,2}", 6), ("a{x}", 2), ("[z-a]", 4), ("\\q", 1), ("\\", 1),
        ("(?=a)", 1), ("(?<a>b)(?<a>c)", 10), ("\\xZZ", 2), ("a{1001}", 6),
    ];
    for (const (pattern, offset) of cases) {
        const error = Regex.parse(*pattern).err();
        assert(error != null && error!.offset == *offset as usize, `${pattern}: ${error.map((item) => item.offset) ?? 99}`);
    }
    assert(Regex.parse("((a{1000}){1000}){1000}").isErr() && Regex.parse(&"(".repeat(100000)).isErr());
}

test "patterns that are slow elsewhere" {
    const text = "a".repeat(20000);
    const start = Instant.now();
    assert(!Regex.parse("(a*)*b")!.matches(&text) && !Regex.parse("(a|aa)+$b")!.matches(&text) && !Regex.parse("(x+x+)+y")!.matches(&text));
    assert(start.elapsed() < Duration.fromSeconds(5));
}

test "patterns that need too much" {
    const start = Instant.now();
    // Nothing, a billion billion times.
    let nothing = String.from("(?:)");
    for (const _ of 0..6) { nothing = `(?:${nothing}{1000})`; }
    assert(Regex.parse(&nothing)!.matches("a"));
    // Every group makes every state larger.
    assert(Regex.parse(&"()".repeat(15000)).isErr() && Regex.parse(&"(a)".repeat(300)).isOk());
    assert(start.elapsed() < Duration.fromSeconds(5));
}
