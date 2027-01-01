// Width, side, and decimal places of values in templates.
struct Point implements Display { x: i32; y: i32; }

test "numbers stand on the right and everything else on the left" {
    const (count, name) = (42, "añb");
    assert(`[${count:6}] [${name:6}]` == "[    42] [añb   ]");
    assert(`[${count:<6}] [${name:>6}] [${name:^6}]` == "[42    ] [   añb] [ añb  ]");
    assert(`${count:1}${name:2}` == "42añb");
    assert(`[${&count:4}] [${Some(3):>10}] [${[1, 2]:8}]`.length == 30);
    assert(`[${Point { x: 1, y: 2 }:>24}]` == `[${Point { x: 1, y: 2 }.toString().padStart(24)}]`);
}

test "decimal places" {
    const price = 3.14159;
    assert(`${price:.2} ${price:8.2} ${price:<8.3}|` == "3.14     3.14 3.142   |");
    assert(`${1.5 as f32:.3} ${2.5:.0} ${price:10}` == "1.500 2    3.14159");
}

test "zeros after the sign" {
    assert(`${7:03} ${-7:04} ${-3.75:08.1} ${"7":>03}` == "007 -007 -00003.8 007");
}

test "formats next to other colons and templates" {
    const isOpen = true;
    assert(`${isOpen ? "a" : "b":3}|${`${5:2}`:>4}|` == "a  |   5|");
}

test "an index can choose where a range starts and ends" {
    const text = "abcdef";
    const isLong = text.length > 2;
    assert(text[isLong ? 1 : 2..] == "bcdef" && text[..isLong ? 1 : 2] == "a");
    assert(text[isLong ? 1 : 2..isLong ? 4 : 5] == "bcd" && [1, 2, 3][..=isLong ? 1 : 0] == [1, 2]);
}

test "a letter chooses the notation of an integer" {
    const byte: u8 = 'A';
    assert(`${byte:x} ${byte:08b} ${byte:o} ${0xBEEF:X} ${0xBEEF:08x} ${0xBEEF:<6X}|` == "41 01000001 101 BEEF 0000beef BEEF  |");
    assert(`${0:x} ${-1 as i8:x} ${-2 as i64:X} ${0 as u128 - 0 + 1 << 100:x}` == `0 ff FFFFFFFFFFFFFFFE 1${"0".repeat(25)}`);
    assert(`${&byte:c}${byte:>3c}${0x1F980 as u32:c}|${byte:3c}|` == "A  A🦀|A  |");
    assert(`${0xD800:c}${-1:c}` == "\u{FFFD}\u{FFFD}");
}
