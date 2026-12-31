import { assertText } from "std/testing";
import { PI, gcd, infinity, integerSqrt, lcm, notANumber, radians } from "std/math";
import { DateTime, Duration, Instant, daysInMonth, sleep } from "std/time";
import { Random, secureBytes } from "std/random";
import * as path from "std/path";

test "integers" {
    assert((2 as i64).pow(40) == 1099511627776 && (-3).abs() == 3 && (5).clamp(0, 3) == 3, "helpers");
    assert((0x81 as u8).rotateLeft(1) == 3 && (1 as u32).rotateRight(1) == 0x80000000, "rotation");
    assert(gcd(48, -18) == 6 && lcm(4, 6) == 12 && integerSqrt(99) == 9, "number theory");
    const wide = (1 as u128) << 100;
    assert(wide.toBase(16) == `1${"0".repeat(25)}` && wide.toBase(10) == wide.toString(), "128 bits in a base");
    assert((0 - wide as i128).toBase(2) == `-1${"0".repeat(100)}` && wide.rotateLeft(30) == 4 && wide.rotateRight(100) == 1, "128 bits");
    assert((3 as u8).checkedPow(5) == 243 && (2 as u8).checkedPow(8).isNone() && (0 as i32).checkedPow(0) == 1 && (-2 as i8).checkedPow(7) == -128, "powers");
    assert((64).isPowerOfTwo() && !(0).isPowerOfTwo() && !(-128 as i8).isPowerOfTwo() && !(6).isPowerOfTwo(), "powers of two");
    assert((65 as u8).nextPowerOfTwo() == 128 && (129 as u8).nextPowerOfTwo().isNone() && (0).nextPowerOfTwo() == 1, "next power");
    assert((-100 as i8).saturatingMul(2) == -128 && (-100 as i8).saturatingMul(-2) == 127 && (200 as u8).saturatingMul(2) == 255, "saturation");
    assert((255).toBase(16) == "ff" && (-5).toBase(2) == "-101", "bases");
    assert((250 as u8).saturatingAdd(9) == 255 && (-100 as i8).saturatingSub(100) == -128, "saturation");
}

test "wrapping arithmetic" {
    assert(250.wrappingAdd(10) == 260);
    const byte: u8 = 250;
    assert(byte.wrappingAdd(10) == 4 && byte.wrappingMul(2) == 244);
    assert((3 as u8).wrappingSub(5) == 254);
}

test "both float types have the same functions" {
    const x: f32 = 2.25;
    assert(x.sqrt() == 1.5 && x.floor() == 2.0 && (-x).abs() == x);
    assert(x.max(3.0) == 3.0 && x.clamp(0.0, 1.0) == 1.0 && x.pow(2.0) == 5.0625);
}

test "floats" {
    assert((2.0).sqrt() * (2.0).sqrt() - 2.0 < 1e-15, "sqrt");
    assert(radians(180.0) == PI && (PI / 2.0).sin() == 1.0, "trigonometry");
    assert((2.5).round() == 3.0 && (-2.5).floor() == -3.0 && (2.1).ceil() == 3.0, "rounding");
    assert(notANumber().isNaN() && !infinity().isFinite() && (1.0).isFinite(), "special values");
    assert(`${0.1} ${1.0} ${1e21} ${-0.5} ${1.0 / 3.0}` == "0.1 1.0 1e+21 -0.5 0.3333333333333333", `${1e21}`);
    assert(`${0.1 as f32}` == "0.1" && (3.14159).toFixed(2) == "3.14", "formatting");
    assert("1.5e3".parseF64()! == 1500.0 && "x".parseF64() == null && "1.".parseF64()! == 1.0, "parsing");
}

test "text" {
    assert("a,b,,c".split(",").collect().length == 4, "split");
    assert("  x y ".trim() == "x y" && "abc".indexOf("c")! == 2 && "abab".lastIndexOf("ab")! == 2, "search");
    assert("héllo".chars().count() == 5 && "ab".repeat(3) == "ababab", "characters");
    assert("a-b-c".replace("-", "+") == "a+b+c" && "Ab".toUpperAscii() == "AB", "changes");
    assert("7".padStart(3) == "  7" && "7".padEnd(3) == "7  ", "padding");
    assert("7".padStart(3, "0") == "007" && "é".padEnd(3, "·") == "é··", "other padding");
    assert("-9223372036854775808".parseI64()! == -9223372036854775808 && "9223372036854775808".parseI64() == null, "limits");
    assert("ff".parseU64Base(16)! == 255 && "".parseU64() == null, "bases");
    let text = String.new();
    for (const scalar of "aé€😀".chars()) { text.pushChar(scalar); }
    assert(text == "aé€😀" && text.length == 10, "UTF-8");
    let lines = String.new();
    for (const line of "a\r\nb\n\nc".lines()) { lines.push(`[${line}]`); }
    assert(lines == "[a][b][][c]", lines.asStr());
}

struct Point implements Display {
    x: i32;

    function format(self: &Self, out: &mut String): void {
        out.push(`x=${self.x}`);
    }
}

test "every displayable value converts to text" {
    assert(42.toString() == "42");
    assert((1.5).toString() == "1.5");
    assert("a".toString() == "a");
    assert(true.toString() == "true");
    assert((-7).toString().padStart(4) == "  -7");
    assert(Point { x: 3 }.toString() == "x=3");
    const shown: &dyn Display = &Point { x: 4 };
    assert(shown.toString() == "x=4");
}

test "durations and dates" {
    const start = Instant.now();
    sleep(Duration.fromMilliseconds(2));
    assert(start.elapsed() >= Duration.fromMilliseconds(2), "sleep");
    assert(`${Duration.fromMilliseconds(1500)} ${Duration.fromNanoseconds(5)}` == "1.50s 5ns", "format");
    assert(`${DateTime.fromUnix(0)}` == "1970-01-01T00:00:00Z", "epoch");
    assert(`${DateTime.fromUnix(951782400000000000)}` == "2000-02-29T00:00:00Z", "leap day");
    assert(`${DateTime.fromUnix(-1000000)}` == "1969-12-31T23:59:59.999Z", "before the epoch");
    const moment = DateTime.parse("2024-05-01T12:30:15.250+02:00")!;
    assert(`${moment}` == "2024-05-01T10:30:15.250Z" && moment.weekday() == 3, `${moment}`);
    // These are outside of the years with four digits.
    assert(DateTime.parse("0000-01-01T00:00:00+01:00") == null && DateTime.parse("9999-12-31T23:59:59-01:00") == null, "years");
    assert(DateTime.fromUnixSeconds(-62167219201).toString() == "-0001-12-31T23:59:59Z", "a negative year");
    assert(DateTime.parse("2023-02-29T00:00:00Z") == null && daysInMonth(2024, 2) == 29, "validation");
    for (const day of 0..50000) {
        const date = DateTime.fromUnix(day as i64 * 86400000000000);
        assert(date.unixSeconds() == day as i64 * 86400, "round trip");
    }
}

test "random numbers" {
    let wide = Random.seeded(3);
    const (low, high) = (-9223372036854775807 as i64, 9223372036854775807 as i64);
    let (negative, positive) = (0, 0);
    for (const _ of 0..100) { if (wide.range(low, high) < 0) { negative += 1; } else { positive += 1; } }
    assert(negative > 20 && positive > 20, "a wide range");
    let (a, b) = (Random.seeded(1), Random.seeded(1));
    for (const _ of 0..100) { assert(a.next() == b.next(), "deterministic"); }
    let seen: [u32; 6] = [0; 6];
    for (const _ of 0..6000) { seen[a.below(6) as usize] += 1; }
    for (const count of seen) { assert(count > 800 && count < 1200, "uniform"); }
    for (const _ of 0..100) {
        const x = a.range(-5, 5);
        const y = a.float();
        assert(x >= -5 && x < 5 && y >= 0.0 && y < 1.0, "ranges");
    }
    let items = Vector.from([1, 2, 3, 4, 5, 6, 7, 8]);
    a.shuffle(&mut items);
    assert(items.reduce(0, (sum, x) => sum + *x) == 36, "shuffle keeps elements");
    let bytes: [u8; 32] = [0; 32];
    secureBytes(&mut bytes).expect("random bytes");
    assert(!bytes.every((x) => *x == 0), "secure bytes");
}

test "paths" {
    assert(path.join("a/", "b") == "a/b" && path.join("a", "/b") == "/b" && path.join("", "b") == "b", "join");
    assert(path.directory("/a/b.txt") == "/a" && path.directory("/a") == "/" && path.directory("a") == "", "directory");
    assert(path.fileName("a/b.tar.gz") == "b.tar.gz" && path.extension("a.d/b.tar.gz") == "gz", "names");
    assert(path.stem("a/.config") == ".config" && path.stem("a/x.dm") == "x", "stem");
    assert(path.normalize("/a/./b//../c/") == "/a/c" && path.normalize("../a/..") == "..", "normalize");
    assert(path.normalize("C:\\a\\..\\b") == "C:/b" && path.isAbsolute("C:/x"), "Windows paths");
    assert(path.relative("/a/b/c", "/a/d") == "../../d" && path.relative("a", "a") == ".", "relative");
}

test "invalid UTF-8 is replaced" {
    assert(String.fromUtf8Lossy("héllo".bytes()) == "héllo");
    assert(String.fromUtf8Lossy([65, 255, 66, 195]) == "A\u{FFFD}B\u{FFFD}");
    assert(String.fromUtf8Lossy([]).isEmpty());
}

test "changing text in the middle" {
    let text = String.from("aé😀");
    assert(text.pop() == 0x1F600 && text.pop() == 0xE9 && text == "a");
    assert(text.pop() == 'a' as u32 && text.pop() == null && text.isEmpty());
    text.push("né");
    text.insert(1, "ou");
    text.insert(text.length, "!");
    assert(text == "noué!");
    text.removeRange(1, 5);
    assert(text == "n!");
}

test "arithmetic with dates" {
    const start = DateTime.parse("2024-01-31T23:59:59.750Z")!;
    assertText(`${start.plus(Duration.fromMilliseconds(250))}`, "2024-02-01T00:00:00Z");
    assertText(`${start.plus(Duration.fromMilliseconds(-750))}`, "2024-01-31T23:59:59Z");
    assertText(`${start.plusMonths(1).startOfDay()}`, "2024-02-29T00:00:00Z");
    assertText(`${start.plusMonths(-14).startOfDay()}`, "2022-11-30T00:00:00Z");
    const later = start.plus(Duration.fromSeconds(86400 * 400));
    assert(later.since(&start) == Duration.fromSeconds(86400 * 400) && start.since(&later) == Duration.fromSeconds(-86400 * 400));
    assert(DateTime.fromDate(2023, 2, 29) == null && DateTime.fromDate(2024, 12, 31)!.dayOfYear() == 366);
}

test "dates in other forms" {
    const time = DateTime.parse("2024-05-01T14:03:09.25Z")!;
    assertText(time.toText("%A, %d %B %Y, %I:%M %p"), "Wednesday, 01 May 2024, 02:03 PM");
    assertText(time.toText("%F %T.%f %y %a %b %j 100%% ü"), "2024-05-01 14:03:09.250000 24 Wed May 122 100% ü");
    assertText(DateTime.fromUnix(0).toText("%I%p"), "12AM");
    assertText(time.toText(""), "");
    const read = (text: str, pattern: str): String => match (DateTime.parseText(text, pattern)) { Some(time) => `${time}`, None => "none".toString() };
    assertText(read("01/may/2024:14:03:09", "%d/%b/%Y:%T"), "2024-05-01T14:03:09Z");
    assertText(read("ü 3 September 99", "ü 3 %B %y"), "1999-09-01T00:00:00Z");
    assertText(read("12:30 am", "%I:%M %p"), "1970-01-01T00:30:00Z");
    assertText(read("12:30 PM", "%I:%M %p"), "1970-01-01T12:30:00Z");
    assertText(read("14:03:09.250000", "%T.%f"), "1970-01-01T14:03:09.250Z");
    for (const (text, pattern) of [("2023-02-29", "%F"), ("2024-05-1", "%F"), ("24:00:00", "%T"), ("2024-05-01 ", "%F"), ("x", "%b"), ("ö", "ü"), ("13:00 PM", "%I:%M %p"), ("", "%Y")]) {
        assertText(read(*text, *pattern), "none");
    }
}
