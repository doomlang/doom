import {
    checkPassword, checkSignature, constantTimeEquals, decrypt, deriveKey, encrypt, ExchangeKey, hashPassword, Hmac, keyFromPassword, scrypt, SigningKey,
} from "std/crypto";
import { sha1, Sha256, Sha512 } from "std/hash";
import { decode, encode } from "std/hex";
import { assertText } from "std/testing";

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

function key(text: str): [u8; 32] {
    let out: [u8; 32] = [0; 32];
    (&mut out).copyFrom(&decode(text)!);
    return out;
}

test "signatures" {
    // RFC 8032, section 7.1
    const first = SigningKey.fromSecret(&key("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"));
    assertText(&encode(&first.publicKey()), "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    const empty = first.sign([]);
    assertText(
        &encode(&empty),
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
    );
    const second = SigningKey.fromSecret(&key("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"));
    const signature = second.sign(&[0x72]);
    assertText(
        &encode(&signature),
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
    );
    const public = second.publicKey();
    assert(checkSignature(&public, &[0x72], &signature));
    assert(checkSignature(&first.publicKey(), [], &empty));
    assert(!checkSignature(&public, &[0x73], &signature));
    assert(!checkSignature(&public, [], &signature));
    assert(!checkSignature(&first.publicKey(), &[0x72], &signature));
    assert(!checkSignature((&public)[..31], &[0x72], &signature));
    assert(!checkSignature(&public, &[0x72], (&signature)[..63]));
}

test "changed signatures" {
    const signing = SigningKey.new().expect("random numbers");
    const again = SigningKey.fromSecret(&signing.secret());
    assert(signing.publicKey() == again.publicKey());
    const signature = signing.sign("message".bytes());
    assert(checkSignature(&again.publicKey(), "message".bytes(), &signature));
    for (const bit of 0..512) {
        let changed = signature;
        changed[bit / 8] ^= 1 << (bit % 8) as u8;
        assert(!checkSignature(&again.publicKey(), "message".bytes(), &changed));
    }
    // The same number plus the order of the curve is a second form of a
    // signature, which has to be refused.
    const order = decode("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")!;
    let other = signature;
    let carry: u32 = 0;
    for (const i of 0..32) {
        const sum = signature[32 + i] as u32 + order[i] as u32 + carry;
        other[32 + i] = (sum & 255) as u8;
        carry = sum >> 8;
    }
    assert(!checkSignature(&again.publicKey(), "message".bytes(), &other));
    // Public keys that are no points, or not in their only form.
    for (const wrong of ["0200000000000000000000000000000000000000000000000000000000000000", "f0ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f", "0100000000000000000000000000000000000000000000000000000000000080"]) {
        assert(!checkSignature(&decode(*wrong)!, "message".bytes(), &signature));
    }
}

test "shared keys" {
    // RFC 7748, section 6.1
    const alice = ExchangeKey.fromSecret(&key("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"));
    const bob = ExchangeKey.fromSecret(&key("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"));
    assertText(&encode(&alice.publicKey()), "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a");
    assertText(&encode(&bob.publicKey()), "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f");
    const shared = alice.agree(&bob.publicKey())!;
    assertText(&encode(&shared), "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742");
    assert(bob.agree(&alice.publicKey())! == shared);
    // Keys that would make the secret known to everybody.
    const nothing: [u8; 32] = [0; 32];
    let one = nothing;
    one[0] = 1;
    assert(alice.agree(&nothing) == null && alice.agree(&one) == null && alice.agree([]) == null);
}

test "keys from passwords with scrypt" {
    // RFC 7914, section 12
    let out: [u8; 64] = [0; 64];
    scrypt([], [], 4, 1, 1, &mut out);
    assertText(
        &encode(&out),
        "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906",
    );
    scrypt("password".bytes(), "NaCl".bytes(), 10, 8, 16, &mut out);
    assertText(
        &encode(&out),
        "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b3731622eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640",
    );
}

test "stored passwords" {
    const stored = hashPassword("correct horse").expect("random numbers");
    assert(stored.startsWith("$scrypt$ln=15,r=8,p=3$"));
    assert(checkPassword("correct horse", &stored) && !checkPassword("correct horsf", &stored));
    const wrong = [
        "", "x", "$scrypt$", "$scrypt$ln=4,r=1,p=1$$", "$scrypt$ln=99,r=8,p=1$AAAA$AAAAAAAAAAAAAAAAAAAAAA", "$scrypt$ln=20,r=20,p=1$AAAA$AAAAAAAAAAAAAAAAAAAAAA",
        "$scrypt$ln=4,r=0,p=1$AAAA$AAAAAAAAAAAAAAAAAAAAAA", "$scrypt$ln=4,r=1$AAAA$AAAAAAAAAAAAAAAAAAAAAA", "$other$ln=4,r=1,p=1$AAAA$AAAAAAAAAAAAAAAAAAAAAA",
        "$scrypt$ln=4,r=1,p=1$AAAA$A!AAAAAAAAAAAAAAAAAAAA", "$scrypt$ln=4,r=1,p=1$AAAA$AAAAAAAAAAAAAAAAAAAAAA",
    ];
    for (const text of wrong) { assert(!checkPassword("x", *text)); }
}
