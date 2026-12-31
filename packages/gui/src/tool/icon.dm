// Icons in the formats of macOS and Windows, and the resources of a program for
// Windows, which have its icon, version, and manifest.
import { ByteWriter } from "std/binary";
import { Version } from "std/semver";
import { Picture } from "./png.dm";

export function icns(picture: &Picture): Vector<u8> {
    let parts = ByteWriter.new();
    const kinds: [](str, usize) = &[
        ("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64), ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024),
    ];
    for (const (name, size) of kinds) {
        const content = picture.resized(*size).encode();
        parts.append(name.bytes());
        parts.bigEndian((content.length + 8) as u32);
        parts.append(&content);
    }
    let file = ByteWriter.new();
    file.append("icns".bytes());
    file.bigEndian((parts.bytes.length + 8) as u32);
    file.append(&parts.bytes);
    return file.bytes;
}

const SIZES: []usize = &[16, 20, 24, 32, 40, 48, 64, 256];

// One size for Windows. Only the largest is a PNG, which older parts of the
// system do not read in small icons.
function image(picture: &Picture, size: usize): Vector<u8> {
    const small = picture.resized(size);
    if (size == 256) { return small.encode(); }
    let out = ByteWriter.new();
    out.littleEndian(40 as u32);
    out.littleEndian(size as u32);
    // The colors, and below them a mask of one bit for each dot
    out.littleEndian((size * 2) as u32);
    out.littleEndian(1 as u16);
    out.littleEndian(32 as u16);
    for (const _ of 0..6) { out.littleEndian(0 as u32); }
    let mask = Vector<u8>.new();
    const line = (size + 31) / 32 * 4;
    for (const row of 0..size) {
        const y = size - 1 - row;
        let bits = Vector<u8>.new();
        bits.resize(line, 0);
        for (const x of 0..size) {
            const at = (y * size + x) * 4;
            const dot = small.dots[at..at + 4];
            out.append(&[dot[2], dot[1], dot[0], dot[3]]);
            if (dot[3] == 0) { bits[x / 8] |= 0x80 >> (x % 8) as u8; }
        }
        mask.append(&bits);
    }
    out.append(&mask);
    return out.bytes;
}

// The list of sizes in files and in resources, where `place` tells where each
// image is.
function list(images: []Vector<u8>, addPlace: (&mut ByteWriter, usize) => void): Vector<u8> {
    let out = ByteWriter.new();
    out.littleEndian(0 as u16);
    out.littleEndian(1 as u16);
    out.littleEndian(images.length as u16);
    for (const (i, content) of images.iterate().enumerate()) {
        const size = (SIZES[i] % 256) as u8;
        out.append(&[size, size, 0, 0, 1, 0, 32, 0]);
        out.littleEndian(content.length as u32);
        addPlace(&mut out, i);
    }
    return out.bytes;
}

export function ico(picture: &Picture): Vector<u8> {
    const images = SIZES.map((size) => image(picture, *size));
    let place = 6 + images.length * 16;
    let file = list(&images, (out, i) => {
        out.littleEndian(place as u32);
        place += images[i].length;
    });
    for (const content of &images) { file.append(content); }
    return file;
}

// What Windows shows about a program.
export struct About {
    name: String;
    version: Version;
    publisher: String;
    copyright: String;
    // The name of the file.
    file: String;
}

// More bytes for `resources`, which a program finds as RCDATA with this number.
export function data(number: u16, content: []u8): Vector<u8> {
    let out = ByteWriter.new();
    addResource(&mut out, 10, number, content);
    return out.bytes;
}

// A file for the linker with the resources of a program.
export function resources(picture: &Picture, about: &About): Vector<u8> {
    let out = ByteWriter.new();
    // Every file starts with an empty one.
    addResource(&mut out, 0, 0, &[]);
    const images = SIZES.map((size) => image(picture, *size));
    for (const (i, content) of images.iterate().enumerate()) { addResource(&mut out, 3, i as u16 + 1, content); }
    addResource(&mut out, 14, 1, &list(&images, (out, i) => out.littleEndian(i as u16 + 1)));
    addResource(&mut out, 16, 1, &versionOf(about));
    addResource(&mut out, 24, 1, MANIFEST.bytes());
    return out.bytes;
}

function addResource(out: &mut ByteWriter, kind: u16, name: u16, content: []u8): void {
    out.littleEndian(content.length as u32);
    out.littleEndian(32 as u32);
    for (const number of [kind, name]) {
        out.littleEndian(0xffff as u16);
        out.littleEndian(*number);
    }
    out.littleEndian(0 as u32);
    out.littleEndian((kind == 0 ? 0 : 0x1030) as u16);
    // English in the United States, or neutral for the manifest
    out.littleEndian((kind == 0 || kind == 24 ? 0 : 0x409) as u16);
    out.littleEndian(0 as u32);
    out.littleEndian(0 as u32);
    out.append(content);
    fill(&mut out.bytes);
}

function fill(bytes: &mut Vector<u8>): void { while (bytes.length % 4 != 0) { bytes.push(0); } }

// A part of the version, which can have others inside. The length counts
// letters for text and bytes for the rest.
function part(name: str, isText: bool, value: []u8, inner: []Vector<u8>): Vector<u8> {
    let out = ByteWriter.new();
    out.littleEndian(0 as u16);
    out.littleEndian((isText ? value.length / 2 : value.length) as u16);
    out.littleEndian((isText ? 1 : 0) as u16);
    out.append(&wide(name));
    fill(&mut out.bytes);
    out.append(value);
    for (const child of inner) {
        fill(&mut out.bytes);
        out.append(child);
    }
    const size = out.bytes.length;
    out.bytes[0] = (size & 255) as u8;
    out.bytes[1] = (size >> 8) as u8;
    return out.bytes;
}

function wide(text: str): Vector<u8> {
    let out = ByteWriter.new();
    for (const char of text.chars()) {
        if (char < 0x10000) {
            out.littleEndian(char as u16);
        } else {
            // Two units for characters such as emoji
            out.littleEndian((0xd800 + (char - 0x10000 >> 10)) as u16);
            out.littleEndian((0xdc00 + (char - 0x10000 & 0x3ff)) as u16);
        }
    }
    out.littleEndian(0 as u16);
    return out.bytes;
}

function versionOf(about: &About): Vector<u8> {
    const version = &about.version;
    const (high, low) = ((version.major << 16 | version.minor & 0xffff) as u32, (version.patch << 16) as u32);
    let fixed = ByteWriter.new();
    const words: [u32; 13] = [0xfeef04bd, 0x10000, high, low, high, low, 0x3f, 0, 0x40004, 1, 0, 0, 0];
    for (const word of words) { fixed.littleEndian(*word); }
    const number = `${version}`;
    const texts = [
        ("CompanyName", about.publisher.asStr()), ("FileDescription", about.name.asStr()), ("FileVersion", number.asStr()),
        ("InternalName", about.name.asStr()), ("LegalCopyright", about.copyright.asStr()), ("OriginalFilename", about.file.asStr()),
        ("ProductName", about.name.asStr()), ("ProductVersion", number.asStr()),
    ].map((entry) => part(entry.0, true, &wide(entry.1), &[]));
    const table = part("040904b0", true, &[], &texts);
    const strings = part("StringFileInfo", true, &[], &[table]);
    const language = part("Translation", false, &[9, 4, 0xb0, 4], &[]);
    const known = part("VarFileInfo", true, &[], &[language]);
    return part("VS_VERSION_INFO", false, &fixed.bytes, &[strings, known]);
}

// New buttons, sharp text on every screen, and no question for the rights of an
// administrator.
const MANIFEST = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
    <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
  </requestedPrivileges></security></trustInfo>
  <dependency><dependentAssembly>
    <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
  </dependentAssembly></dependency>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1"><application>
    <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
  </application></compatibility>
  <application xmlns="urn:schemas-microsoft-com:asm.v3"><windowsSettings>
    <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
    <longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
  </windowsSettings></application>
</assembly>
`;

test "icons" {
    let picture = Picture.empty(32, 32);
    for (const i of 0..picture.dots.length) { picture.dots[i] = (i % 251) as u8; }
    const file = ico(&picture);
    assert(file[..6] == [0 as u8, 0, 1, 0, 8, 0][..] && file[6] == 16 && file[6 + 7 * 16] == 0);
    // The last image starts where its entry says.
    const entry = &file[6 + 7 * 16..];
    const at = entry[12] as usize | entry[13] as usize << 8 | entry[14] as usize << 16;
    assert(file[at + 1..at + 4] == "PNG".bytes());
    const all = icns(&picture);
    const size = all[7] as usize | all[6] as usize << 8 | all[5] as usize << 16;
    assert(all.startsWith("icns".bytes()) && size == all.length);
    const about = About {
        name: "Näme".toString(), version: Version.parse("1.2.3")!, publisher: "Me".toString(), copyright: "".toString(), file: "a.exe".toString(),
    };
    assert(resources(&picture, &about).length % 4 == 0);
}
