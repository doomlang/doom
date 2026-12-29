import { byteAt } from "std/bytes";
import { Token } from "../frontend/tokens.dm";

// Standard module IDs cannot overlap the bounded local module table.
export function standardModule(source: &ByteBuffer, start: i32, end: i32): i32 {
    const length = end - start;
    if (length < 6 || byteAt(source, start) != 115 || byteAt(source, start + 1) != 116
        || byteAt(source, start + 2) != 100 || byteAt(source, start + 3) != 47) { return 0; }
    if (length == 6 && pack(&source, start + 4, end) == 13171) { return 1; } // fs
    if (length == 9 && pack(&source, start + 4, end) == 26562343667) { return 2; } // bytes
    if (length == 9 && pack(&source, start + 4, end) == 26281047273) { return 3; } // ascii
    if (length == 6 && pack(&source, start + 4, end) == 13551) { return 4; } // io
    if (length == 8 && pack(&source, start + 4, end) == 242906852) { return 5; } // simd
    if (length == 10 && pack(&source, start + 4, end) == 3398876902130) { return 6; } // buffer
    if (length == 7 && pack(&source, start + 4, end) == 1817325) { return 7; } // num
    if (length == 8 && pack(&source, start + 4, end) == 244939892) { return 9; } // text
    if (length == 8 && pack(&source, start + 4, end) == 236485224) { return 8; } // path
    if (length == 9 && pack(&source, start + 4, end) == 27602399987) { return 10; } // files
    if (length == 10 && pack(&source, start + 4, end) == 3621569540835) { return 11; } // i32vec
    if (length == 7 && pack(&source, start + 4, end) == 1716984) { return 12; } // hex
    if (length == 8 && pack(&source, start + 4, end) == 247280440) { return 13; } // utf8
    if (length == 7 && pack(&source, start + 4, end) == 1636854) { return 14; } // csv
    if (length == 10 && pack(&source, start + 4, end) == 3395672373625) { return 15; } // binary
    if (length == 10 && pack(&source, start + 4, end) == 3978712429298) { return 16; } // semver
    if (length == 12 && pack(&source, start + 4, end) == 56192939360844525) { return 17; } // checksum
    if (length == 8 && pack(&source, start + 4, end) == 245102316) { return 18; } // toml
    if (length == 8 && pack(&source, start + 4, end) == 224196590) { return 19; } // json
    if (length == 10 && pack(&source, start + 4, end) == 3393535433524) { return 20; } // base64
    if (length == 7 && pack(&source, start + 4, end) == 1931625) { return 21; } // uri
    if (length == 10 && pack(&source, start + 4, end) == 4080728176500) { return 22; } // varint
    return 0;
}

function pack(source: &ByteBuffer, start: i32, end: i32): i64 {
    let value: i64 = 0;
    let offset = start;
    while (offset < end) {
        value = value * 128 + (byteAt(source, offset) as i64);
        offset = offset + 1;
    }
    return value;
}

function named(source: &ByteBuffer, name: Token, length: i32, prefix: i64, suffix: i64): bool {
    if (name.end - name.start != length) { return false; }
    let split = name.end;
    if (length > 8) { split = name.start + 8; }
    return pack(&source, name.start, split) == prefix && pack(&source, split, name.end) == suffix;
}

export struct Intrinsic {
    operation: i32;
    parameters: i32;
    result: i32;
}

function descriptor(operation: i32, parameters: i32, result: i32): Intrinsic {
    return Intrinsic { operation: operation, parameters: parameters, result: result };
}

export function intrinsic(source: &ByteBuffer, name: Token, module: i32): Intrinsic {
    if (module == 257) {
        if (named(&source, name, 11, 65807750870431570, 1667300)) { return descriptor(38, 1, 2000006); } // tryOpenRead
        if (named(&source, name, 12, 65807750870431575, 240810597)) { return descriptor(39, 1, 2000006); } // tryOpenWrite
        if (named(&source, name, 12, 65253362366114292, 205339379)) { return descriptor(42, 1, 2); } // streamStatus
        if (named(&source, name, 12, 65807751652602435, 220034923)) { return descriptor(43, 3, 2); } // tryReadChunk
        if (named(&source, name, 13, 65807753022175845, 18205210475)) { return descriptor(44, 4, 2); } // tryWriteChunk
        if (named(&source, name, 10, 65807750302200516, 13554)) { return descriptor(37, 1, 2); } // tryMakeDir
        if (named(&source, name, 14, 65807751652849249, 3428874614373)) { return descriptor(36, 2, 2); } // tryReplaceFile
        if (named(&source, name, 10, 65807750050675268, 13554)) { return descriptor(34, 2, 2); } // tryListDir
        if (named(&source, name, 8, 62983526074118372, 0)) { return descriptor(40, 1, 2000001); } // openRead
        if (named(&source, name, 9, 62983526084818164, 101)) { return descriptor(41, 1, 2000001); } // openWrite
        if (named(&source, name, 8, 64623857266227813, 0)) { return descriptor(12, 1, 2); } // readByte
        if (named(&source, name, 9, 67496060883352820, 101)) { return descriptor(13, 2, 0); } // writeByte
        if (named(&source, name, 11, 65807751652602438, 1734245)) { return descriptor(30, 3, 2); } // tryReadFile
        if (named(&source, name, 12, 65807753022175845, 148534885)) { return descriptor(31, 2, 2); } // tryWriteFile
        if (named(&source, name, 16, 65807747617896430, 59548513768864360)) { return descriptor(32, 2, 2); } // tryCanonicalPath
        if (named(&source, name, 13, 56162465500262881, 29160405608)) { return descriptor(25, 1, 2000002); } // canonicalPath
    }
    if (module == 260 && named(&source, name, 10, 63555409630248180, 13043)) { return descriptor(29, 1, 0); } // printBytes
    if (module == 260 && named(&source, name, 7, 496526637741678, 0)) { return descriptor(27, 1, 0); } // println
    if (module == 258) {
        if (named(&source, name, 13, 55102602326124137, 31352205548)) { return descriptor(45, 2, 1); } // appendLiteral
        if (named(&source, name, 11, 65199987909044321, 1882739)) { return descriptor(35, 2, 2); } // sha256Parts
        if (named(&source, name, 11, 65199987909042553, 1913587)) { return descriptor(33, 2, 2); } // sha256Bytes
        if (named(&source, name, 8, 55111080057075572, 0)) { return descriptor(26, 0, 2); } // argCount
        if (named(&source, name, 9, 62372804346622821, 114)) { return descriptor(15, 0, 2000002); } // newBuffer
        if (named(&source, name, 8, 63568945652595301, 0)) { return descriptor(16, 2, 0); } // pushByte
        if (named(&source, name, 6, 3399979983092, 0)) { return descriptor(17, 2, 2); } // byteAt
        if (named(&source, name, 10, 55705272065816423, 14952)) { return descriptor(18, 1, 2); } // byteLength
        if (named(&source, name, 8, 55111079809594099, 0)) { return descriptor(19, 1, 2000002); } // argBytes
        if (named(&source, name, 9, 63568945666120012, 69)) { return descriptor(21, 2, 0); } // pushI32LE
        if (named(&source, name, 9, 55705272072315631, 102)) { return descriptor(22, 2, 2); } // byteOrEof
        if (named(&source, name, 8, 65187452774295109, 0)) { return descriptor(23, 3, 0); } // setI32LE
        if (named(&source, name, 13, 65807621725649509, 17972409075)) { return descriptor(24, 2, 0); } // truncateBytes
    }
    if (module == 261) {
        if (named(&source, name, 5, 28293512244, 0)) { return descriptor(50, 4, 2000005); } // i32x4
        if (named(&source, name, 4, 228095845, 0)) { return descriptor(51, 2, 2); } // lane
        if (named(&source, name, 7, 430073513292016, 0)) { return descriptor(52, 2, 2000005); } // addWrap
        if (named(&source, name, 6, 3395684431716, 0)) { return descriptor(53, 2, 2000005); } // bitAnd
        if (named(&source, name, 5, 26528786418, 0)) { return descriptor(54, 2, 2000005); } // bitOr
        if (named(&source, name, 6, 3395684808690, 0)) { return descriptor(55, 2, 2000005); } // bitXor
    }
    return descriptor(-1, 0, 0);
}
