import * as hex from "std/hex";
import * as base64 from "std/base64";
import { Uri, decodeComponent, encodeComponent } from "std/uri";
import { ByteReader, ByteWriter } from "std/binary";
import { Sha256, crc32 } from "std/hash";
import { NpmRange, Requirement, Version } from "std/semver";
import { CsvReader, writeRecord } from "std/csv";

test "hex" {
    assert(hex.encode("az\x00".bytes()) == "617a00", "encode");
    assert(hex.decode("FFa0")! == Vector.from([255 as u8, 160]), "decode");
    assert(hex.decode("f") == null && hex.decode("zz") == null, "errors");
}

test "base64" {
    const cases = [("", ""), ("f", "Zg=="), ("fo", "Zm8="), ("foo", "Zm9v"), ("foob", "Zm9vYg=="), ("foobar", "Zm9vYmFy")];
    for (const (plain, coded) of cases) {
        assert(base64.encode(plain.bytes()) == *coded, "encode");
        assert(base64.decode(*coded)! == plain.bytes().toVector(), "decode");
    }
    assert(base64.encodeUrl(&[255 as u8, 254]) == "__4" && base64.decode("__4")!.length == 2, "URL alphabet");
    assert(base64.decode("Zg=") == null && base64.decode("Zh==") == null && base64.decode("Z") == null, "errors");
}

test "uri" {
    assert(encodeComponent("a b/ü") == "a%20b%2F%C3%BC", "encode");
    assert(decodeComponent("a%20b%2f%C3%BC")! == "a b/ü" && decodeComponent("%f") == null && decodeComponent("%ff") == null, "decode");
    const uri = Uri.parse("https://me@example.com:8080/a/b?x=1&y=a+b%21#top")!;
    assert(uri.scheme! == "https" && uri.user! == "me" && uri.host! == "example.com" && uri.port! == 8080, "authority");
    assert(uri.path == "/a/b" && uri.fragment! == "top", "path");
    const parameters = uri.parameters();
    assert(parameters.length == 2 && parameters[1].1 == "a b!", "query");
    assert(Uri.parse("http://[::1]:80/")!.host! == "[::1]" && Uri.parse("mailto:a@b")!.path == "a@b", "forms");
    assert(Uri.parse("http://a:99999") == null && Uri.parse("a b") == null, "errors");
}

test "binary integers" {
    let writer = ByteWriter.new();
    writer.littleEndian(0x01020304 as u32);
    writer.bigEndian(-2 as i16);
    for (const value of [0 as u64, 127, 128, 300, 18446744073709551615]) { writer.varint(*value); }
    for (const value of [0 as i64, -1, 1, -9223372036854775808]) { writer.signedVarint(*value); }
    assert(writer.bytes[0] == 4 && writer.bytes[4] == 0xFF && writer.bytes[5] == 0xFE, "byte order");
    let reader = ByteReader.new(&writer.bytes);
    assert(reader.littleEndian<u32>()! == 0x01020304 && reader.bigEndian<i16>()! == -2, "fixed width");
    for (const value of [0 as u64, 127, 128, 300, 18446744073709551615]) { assert(reader.varint()! == *value, "varint"); }
    for (const value of [0 as i64, -1, 1, -9223372036854775808]) { assert(reader.signedVarint()! == *value, "signed varint"); }
    assert(reader.remaining() == 0 && reader.varint() == null && reader.take(1) == null, "end");
}

test "digests" {
    assert(crc32("123456789".bytes()) == 0xCBF43926, "crc32");
    assert(hex.encode(&Sha256.digest(&[])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "empty");
    assert(hex.encode(&Sha256.digest("abc".bytes())) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "abc");
    let hash = Sha256.new();
    const chunk = "a".repeat(1000);
    for (const _ of 0..1000) { hash.update(chunk.bytes()); }
    assert(hex.encode(&hash.finish()) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", "a million times a");
}

test "versions" {
    const ordered = [
        "1.0.0-9", "1.0.0-99999999999999999999", "1.0.0-100000000000000000000", "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1",
    ];
    for (const i of 1..ordered.length) {
        assert(Version.parse(ordered[i - 1])! < Version.parse(ordered[i])!, ordered[i]);
    }
    assert(`${Version.parse("1.2.3-a.1+b")!}` == "1.2.3-a.1+b", "format");
    for (const bad of ["1.2", "01.2.3", "1.2.3-", "1.2.3-01", "a.b.c"]) { assert(Version.parse(*bad) == null, *bad); }
    const cases = [
        ("^1.2.3", "1.9.0", true), ("^1.2.3", "2.0.0", false), ("^0.2.3", "0.3.0", false), ("^0.0.3", "0.0.4", false),
        ("~1.2.3", "1.2.9", true), ("~1.2.3", "1.3.0", false), ("1.2", "1.5.0", true), ("=1.2.3", "1.2.4", false),
        (">=1.0.0 <2.0.0", "1.5.0", true), (">=1.0.0 <2.0.0", "2.0.0", false), (">1.0.0", "1.0.0", false),
        ("<=1.0.0", "1.0.0", true), ("*", "9.9.9", true), ("^1.0.0", "1.1.0-beta", false), ("^1.1.0-alpha", "1.1.0-beta", true),
    ];
    for (const (requirement, version, expected) of cases) {
        const accepted = Requirement.parse(*requirement)!.accepts(&Version.parse(*version)!);
        assert(accepted == *expected, `${requirement} with ${version}`);
    }
    // The largest number has no next one.
    const most = "18446744073709551615";
    for (const bad of [`^${most}.0.0`, `~1.${most}.0`, `>0.0.${most}`, `=0.0.${most}`]) { assert(Requirement.parse(&bad) == null, &bad); }
    // The rules of npm, with results of its own library.
    const ranges = [
        ("1.2.3", "1.2.3", true), ("1.2.3", "1.2.4", false), ("^1.0.0 || ^2.0.0", "2.5.0", true), ("^1.0.0||^2.0.0", "3.0.0", false),
        ("1.x", "1.9.0", true), ("1.x", "2.0.0", false), ("1.0 - 2.0", "2.0.9", true), ("1.0 - 2.0", "2.1.0", false),
        ("1.2.3 - 2.3.4", "2.3.4", true), (">= 1.2 < 3", "2.9.9", true), (">= 1.2 < 3", "3.0.0-beta", false), ("", "9.9.9", true),
        ("*", "1.0.0-beta", false), (">1.2", "1.2.9", false), (">1.2", "1.3.0", true), ("<=1.2", "1.2.9", true), ("^0.2.3", "0.3.0", false),
        ("^0.0.x", "0.0.9", true), ("~1", "1.9.0", true), ("~> 1.2.3", "1.3.0", false), ("^1.2.3-beta.2", "1.2.3-beta.4", true),
        ("^1.2.3-beta.2", "1.3.0-beta", false), ("^1.2.3-beta.2", "2.0.0-alpha", false), ("v1.2.3", "1.2.3", true), (">*", "1.0.0", false),
        ("2.x.0", "2.4.0", true), ("2.x.0", "3.0.0", false), ("1.*.3", "1.0.0", true), (">=1.x.3", "7.0.0", true), ("x.1.2", "5.0.0", true),
        ("1.x.99999999999999999999", "1.0.0", true), ("1.2+build", "1.2.9", true),
    ];
    for (const (range, version, expected) of ranges) {
        const accepted = NpmRange.parse(*range)!.accepts(&Version.parse(*version)!);
        assert(accepted == *expected, `${range} with ${version}`);
    }
    for (const bad of ["1.2.3.4", "latest", "^", ">>1", "1..2", "1.2-beta", "1.x.01", "1.x.y", "1 || latest", "99999999999999999999"]) {
        assert(NpmRange.parse(*bad).isNone(), *bad);
    }
    const versions = ["1.0.0", "1.4.0", "1.5.0-beta", "2.0.0"].iterate().map((text) => Version.parse(*text)!).collect();
    assert(NpmRange.parse("1.x")!.best(&versions)!.toString() == "1.4.0" && NpmRange.parse("3")!.best(&versions).isNone());
    assert(Requirement.parse("^x") == null && Requirement.parse("") == null, "errors");
}

test "csv" {
    let out = String.new();
    let count = 0;
    for (const record of CsvReader.new("a,\"b,\"\"c\"\"\",\r\n\"line\nbreak\",2,3")) {
        count += 1;
        assert(record.length == 3, "fields");
        writeRecord(&record, &mut out);
    }
    assert(count == 2 && out == "a,\"b,\"\"c\"\"\",\r\n\"line\nbreak\",2,3\r\n", out.asStr());
}
