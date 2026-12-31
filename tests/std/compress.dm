import { adler32, CompressError, deflate, gunzip, gzip, inflate, unzlib, zlib } from "std/compress";
import { crc32 } from "std/hash";
import { decode } from "std/hex";
import { Random } from "std/random";
import { Entry, EntryKind, packTar, unpackTar } from "std/tar";
import { Duration, Instant } from "std/time";

function agree(bytes: []u8): usize {
    const packed = deflate(bytes);
    assert(inflate(&packed, bytes.length).expect("inflate").asSlice() == bytes);
    if (bytes.length > 0) { assert(match (inflate(&packed, bytes.length - 1)) { Err(error) => error == CompressError.TooLarge, Ok(_) => false }); }
    return packed.length;
}

test "compression restores its input" {
    assert(agree([]) < 6);
    assert(agree("a".bytes()) < 10);
    assert(agree("hello hello hello hello".bytes()) < 20);
    assert(agree("a".repeat(100000).bytes()) < 200);
    let random = Random.seeded(5);
    let noise = Vector<u8>.new();
    for (const _ of 0..70000) { noise.push((random.next() & 255) as u8); }
    // Random bytes are stored as they are.
    assert(agree(&noise) <= noise.length + 20);
    let words = String.new();
    while (words.length < 200000) { words.push(["alpha ", "beta ", "gamma, ", "delta. "][(random.next() & 3) as usize]); }
    assert(agree(words.bytes()) < 60000);
    // Matches that reach back as far as possible.
    let far = Vector<u8>.from(noise[..32768]);
    far.append(noise[..32768]);
    assert(agree(&far) < 34000);
}

test "data from other programs" {
    const plain = gunzip(&decode("1f8b0800000000000203cb48cdc9c95728cf2fca49e102002d3b08af0c000000").expect("hex"), 100);
    assert(plain.expect("gunzip").asSlice() == "hello world\n".bytes());
    // Two files in one.
    let twice = gzip("one ".bytes());
    twice.append(&gzip("two".bytes()));
    assert(gunzip(&twice, 100).expect("gunzip").asSlice() == "one two".bytes());
    assert(unzlib(&decode("789c4bcc490400025f012f").expect("hex"), 10).expect("zlib").asSlice() == "ala".bytes());
}

test "many tiny blocks" {
    // Blocks of ten bits that contain nothing: one bit, two bits for the
    // fixed code, and seven for the end.
    let bytes = Vector<u8>.new();
    const count: usize = 400000;
    bytes.resize(count * 10 / 8 + 2, 0);
    for (const i of 0..count) { bytes[(i * 10 + 1) / 8] |= 1 << ((i * 10 + 1) % 8); }
    // The last one.
    bytes[count * 10 / 8] |= 3;
    const start = Instant.now();
    assert(inflate(&bytes, 10)!.isEmpty());
    assert(start.elapsed() < Duration.fromSeconds(2));
}

test "damaged data" {
    const good = gzip("some text that is long enough, some text".bytes());
    for (const i of 0..good.length) { assert(gunzip(good[..i], 1000).isErr()); }
    let random = Random.seeded(9);
    for (const _ of 0..3000) {
        let bad = good.clone();
        bad[(random.next() % good.length as u64) as usize] = (random.next() & 255) as u8;
        // It must end without a panic.
        const _ = gunzip(&bad, 1000);
    }
    let wrong = good.clone();
    wrong[good.length - 5] ^= 1;
    assert(match (gunzip(&wrong, 1000)) { Err(error) => error == CompressError.Corrupt, Ok(_) => false });
    assert(unzlib(&zlib("x".bytes())[..3], 10).isErr());
}

test "checksums" {
    assert(crc32("123456789".bytes()) == 0xCBF43926 && crc32([]) == 0 && crc32("a".bytes()) == 0xE8B7BE43);
    assert(adler32("Wikipedia".bytes()) == 0x11E60398 && adler32([]) == 1);
}

test "archives" {
    const long = `${"directory/".repeat(15)}file-with-ä-name.txt`;
    let entries = Vector.from([Entry.file("a.txt", "hello".bytes()), Entry.file(&long, &([7; 1000] as [u8; 1000]))]);
    entries.push(Entry { name: String.from("bin/"), kind: EntryKind.Directory, mode: 0o755, modified: 1700000000, bytes: Vector.new() });
    entries.push(Entry { name: String.from("link"), kind: EntryKind.Link(String.from("a.txt")), mode: 0o777, modified: 1, bytes: Vector.new() });
    const archive = packTar(&entries)!;
    assert(archive.length % 512 == 0);
    const back = unpackTar(&archive)!;
    assert(back.length == 4 && back[0].name == "a.txt" && back[0].bytes.asSlice() == "hello".bytes() && back[0].mode == 0o644);
    assert(back[1].name == long && back[1].bytes.length == 1000 && back[1].isInside());
    assert(back[2].kind == EntryKind.Directory && back[2].modified == 1700000000);
    assert(back[3].kind == EntryKind.Link(String.from("a.txt")));
    assert(unpackTar(archive[..600]).isNone() && unpackTar([]).isNone());
    // Some programs leave out the empty blocks at the end.
    const short = archive[..archive.length - 1024];
    assert(unpackTar(short)!.length == 4 && unpackTar(archive[..archive.length - 512])!.length == 4);
    for (const cut of [1, 511, 513, 1024]) {
        const found = unpackTar(short[..short.length - *cut as usize]);
        assert(found.isNone() || found!.length < 4);
    }
    // Only the entry with a long name, without what it belongs to.
    assert(unpackTar(packTar([Entry.file(&long, [])])![..1024]).isNone());
    let bad = archive.clone();
    bad[3] = 'y';
    assert(unpackTar(&bad).isNone());
    for (const name of ["/etc/x", "../x", "a/../../x", "", "c:\\x"]) { assert(!Entry.file(*name, []).isInside(), *name); }
}

test "bits of numbers" {
    assert((40 as u8).leadingZeros() == 2 && (40 as u64).trailingZeros() == 3 && (-1 as i32).countOnes() == 32);
    assert((0 as u16).leadingZeros() == 16 && (0 as u16).trailingZeros() == 16);
}

test "repeating the end of a vector" {
    let items = Vector.from([1, 2, 3]);
    items.repeatEnd(2, 5);
    assert(items.asSlice() == [1, 2, 3, 2, 3, 2, 3, 2]);
    let words = Vector.from([String.from("a"), String.from("b")]);
    words.repeatEnd(1, 2);
    assert(words.join("") == "abbb" && "ab".repeat(5) == "ababababab" && "ä".repeat(3) == "äää" && "x".repeat(0) == "");
}

test "a better match just before the end" {
    // The two bytes after such a long match once became the same match again.
    const long = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEF";
    for (const end of ["", "]", "]}", "]}\n"]) { agree(`xab-${long}-x${long}${*end}`.bytes()); }
}
