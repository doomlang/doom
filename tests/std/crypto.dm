import { constantTimeEquals, decrypt, deriveKey, encrypt, Hmac, keyFromPassword } from "std/crypto";
import { sha1, Sha256, Sha512 } from "std/hash";
import { decode, encode } from "std/hex";

test "digests" {
    assert(encode(&Sha512.digest("abc".bytes())) == "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f");
    assert(encode(&sha1("abc".bytes())) == "a9993e364706816aba3e25717850c26c9cd0d89d");
    const long = "a".repeat(1000);
    assert(encode(&sha1(long.bytes())) == "291e9a6c66994949b57ba5e650361e98fc36b1ba");
    assert(encode(&Sha512.digest(long.bytes()))[..16] == "67ba5535a46e3f86");
    // Pieces of any size give the same digest.
    // Every length of the last block, compared with the hashes of Python.
    let (all256, all512, all1) = (Sha256.new(), Sha512.new(), Vector<u8>.new());
    for (const length of 0..301) {
        let message = Vector<u8>.new();
        for (const i of 0..length) { message.push((i * 7 + length & 255) as u8); }
        all256.update(&Sha256.digest(&message));
        all512.update(&Sha512.digest(&message));
        all1.append(&sha1(&message));
    }
    assert(encode(&all256.finish()) == "60d63ff40b5558727a9b786ac0be9300f7ca58fd9ddd3b2f3681b369018a87dc");
    assert(encode(&all512.finish()) == "e1f2f7d5d8fc48db06ec2a0eed639593f549caffa40245747258761214a3ec07134903fde52ace6cfae161a82097ba01f33a97d48dd6a80d4521d96d7401357e");
    assert(encode(&sha1(&all1)) == "e570432b09ac39935ad256f819b381ba3900dbbd");
    let (small, large) = (Sha256.new(), Sha512.new());
    for (const piece of long.bytes().chunks(77)) {
        small.update(piece);
        large.update(piece);
    }
    assert(small.finish() == Sha256.digest(long.bytes()) && large.finish() == Sha512.digest(long.bytes()));
}

test "message authentication" {
    assert(encode(&Hmac.sign("Jefe".bytes(), "what do ya want for nothing?".bytes())) == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
    // RFC 4231, a key that is longer than a block.
    const code = Hmac.sign(&[0xaa as u8; 131], "Test Using Larger Than Block-Size Key - Hash Key First".bytes());
    assert(encode(&code) == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54");
    assert(constantTimeEquals([1, 2], [1, 2]) && !constantTimeEquals([1, 2], [1, 3]) && !constantTimeEquals([1], [1, 2]));
}

test "derived keys" {
    let key: [u8; 40] = [0; 40];
    keyFromPassword("passwordPASSWORDpassword".bytes(), "saltSALTsaltSALTsaltSALTsaltSALTsalt".bytes(), 4096, &mut key);
    assert(encode(&key) == "348c89dbcbd32b2f32d814b8116e84cf2b17347ebc1800181c4e2a1fb8dd53e1c635518c7dac47e9");
    // RFC 5869, case 1.
    let out: [u8; 42] = [0; 42];
    deriveKey(&[0x0b as u8; 22], &decode("000102030405060708090a0b0c")!, &decode("f0f1f2f3f4f5f6f7f8f9")!, &mut out);
    assert(encode(&out) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865");
}

test "encryption" {
    // RFC 8439, section 2.8.2.
    let key: [u8; 32] = [0; 32];
    for (const i of 0..32) { key[i] = 0x80 + i as u8; }
    const nonce: [u8; 12] = [7, 0, 0, 0, 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47];
    const extra = decode("50515253c0c1c2c3c4c5c6c7")!;
    const text = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
    const sealed = encrypt(&key, &nonce, &extra, text.bytes());
    assert(encode(sealed.asSlice()[..16]) == "d31a8d34648e60db7b86afbc53ef7ec2");
    assert(encode(sealed.asSlice()[text.length..]) == "1ae10b594f09e26a7e902ecbd0600691");
    assert(String.fromUtf8(&decrypt(&key, &nonce, &extra, &sealed)!)! == text);
    for (const i of 0..sealed.length) {
        let changed = sealed.clone();
        changed[i] ^= 1;
        assert(decrypt(&key, &nonce, &extra, &changed) == null);
    }
    assert(decrypt(&key, &nonce, [], &sealed) == null && decrypt(&key, &nonce, &extra, [1, 2]) == null);
    for (const length of [0 as usize, 1, 63, 64, 255, 256, 257, 1000]) {
        const message = Vector.from("x".repeat(*length).bytes());
        assert(decrypt(&key, &nonce, [], &encrypt(&key, &nonce, [], &message))! == message);
    }
}
