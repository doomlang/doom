import { BigInt } from "std/bigint";
import { maxValue, minValue } from "std/core/intrinsics";
import { Random } from "std/random";

function big(text: str): BigInt { return BigInt.parse(text)!; }

test "big integers" {
    const a = big("123456789012345678901234567890");
    const b = big("-987654321098765432109876543210");
    assert(a.plus(&b).toString() == "-864197532086419753208641975320");
    assert(a.minus(&b).toString() == "1111111110111111111011111111100");
    assert(a.times(&b).toString() == "-121932631137021795226185032733622923332237463801111263526900");
    const (quotient, rest) = b.divideBy(&a);
    assert(quotient.toString() == "-8" && rest.toString() == "-9000000000900000000090");
    assert(b.modulo(&a).toString() == "123456780012345678001234567800");
    assert(BigInt.from(2).pow(200).toString() == "1606938044258990275541962092341162602522202993782792835301376");
    assert(BigInt.from(3).powModulo(&big("1000000000000000000000"), &big("1000000007")).toI64()! == 526304509);
    assert(big("1000000000000000000000000").gcd(&big("350000000000000000000")).toString() == "50000000000000000000");
    assert(BigInt.from(minValue<i64>()).toI64()! == minValue<i64>() && BigInt.from(minValue<i64>()).negated().toI64() == null);
    assert(BigInt.fromU64(maxValue<u64>()).toU64()! == maxValue<u64>() && a.toU64() == null);
    assert(BigInt.from(0).toString() == "0" && big("-0") == BigInt.from(0) && big("+007").toI64()! == 7);
    assert(BigInt.parse("") == null && BigInt.parse("-") == null && BigInt.parse("1a") == null);
    assert(a > b && b < BigInt.from(0) && a == a.clone());
    assert(a.shiftLeft(130).shiftRight(130) == a && a.shiftLeft(64) == a.times(&BigInt.from(2).pow(64)) && a.shiftRight(500).isZero());
    assert(BigInt.fromBytes(&a.toBytes()) == a && BigInt.fromBytes([1, 0]).toI64()! == 256);
    let factorial = BigInt.from(1);
    for (const i of 1..31) { factorial = factorial.times(&BigInt.from(i as i64)); }
    assert(factorial.toString() == "265252859812191058636308480000000");
}

// A number whose words are often at the ends of their range.
function sample(random: &mut Random, limit: u64): BigInt {
    const words = random.below(limit) as usize;
    let bytes = Vector<u8>.new();
    for (const _ of 0..words) {
        const kind = random.below(4);
        for (const _ of 0..8) { bytes.push(kind == 0 ? 0 : kind == 1 ? 255 : (random.next() & 255) as u8); }
    }
    const value = BigInt.fromBytes(&bytes);
    return random.chance(0.5) ? value.negated() : value;
}

test "laws of big integers" {
    let random = Random.seeded(7);
    for (const round of 0..400) {
        const size = round < 380 ? 8 as u64 : 200;
        const a = sample(&mut random, size * 2);
        const b = sample(&mut random, size);
        const c = sample(&mut random, size);
        assert(a.plus(&b).minus(&b) == a);
        assert(a.times(&b.plus(&c)) == a.times(&b).plus(&a.times(&c)));
        assert(big(&a.toString()) == a);
        if (b.isZero()) { continue; }
        const (quotient, rest) = a.divideBy(&b);
        assert(quotient.times(&b).plus(&rest) == a && rest.abs() < b.abs() && (rest.isZero() || rest.isNegative() == a.isNegative()));
    }
}

test "text as integers of every type" {
    assert("255".parseInteger<u8>() == Some(255) && "256".parseInteger<u8>().isNone() && "-1".parseInteger<u8>().isNone());
    assert("-128".parseInteger<i8>() == Some(-128) && "128".parseInteger<i8>().isNone() && "+7".parseInteger<i8>() == Some(7));
    const port: u16 | null = "8080".parseInteger();
    assert(port == Some(8080) && "ff".parseInteger<u8>(16) == Some(255) && "zz".parseInteger<i64>(36) == Some(1295));
    assert("340282366920938463463374607431768211455".parseInteger<u128>().isSome() && "340282366920938463463374607431768211456".parseInteger<u128>().isNone());
    for (const text of ["", "-", "+", "1a", " 1", "--1", "1_0"]) { assert(text.parseInteger<i32>().isNone(), *text); }
}
