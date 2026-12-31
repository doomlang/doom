// Packages for Debian and Fedora and their relatives, and an archive for the others.
import { gzip } from "std/compress";
import { currentDirectory, exists, removeTree, rename, walkDirectory } from "std/fs";
import { Command } from "std/process";
import { Entry, EntryKind, extractEntries, packTar } from "std/tar";
import { escapeXml } from "std/xml";
import { Manifest } from "../manifest.dm";
import { Build, compile, load, OUTPUT, resourceEntries, save } from "./bundle.dm";
import { categoryOf } from "./category.dm";
import { hasProgram, quietly, Step } from "./project.dm";

export function bundleLinux(build: &mut Build): Step<void> {
    const name = build.name().toString();
    const program = `${OUTPUT}/${name}`;
    compile(build, &program, &[])?;
    const tree = systemFiles(build)?;
    makeDebian(build, &tree)?;
    if (hasProgram("rpmbuild")) { makeFedora(build, &tree)?; } else { println("there is no rpmbuild, so there is no package for Fedora"); }
    return makeArchive(build);
}

function fileEntry(name: str, mode: u32, bytes: []u8): Entry {
    return Entry { name: name.toString(), kind: EntryKind.File, mode: mode, modified: 0, bytes: Vector.from(bytes) };
}

// Everything that a package installs. Paths have no slash at the start.
function systemFiles(build: &Build): Step<Vector<Entry>> {
    const manifest = &build.project.manifest;
    const (name, id) = (build.name(), &manifest.gui.identifier);
    let tree = Vector.of([
        fileEntry(&`usr/lib/${name}/${name}`, 0o755, &load(&build.program)?),
        Entry { name: `usr/bin/${name}`, kind: EntryKind.Link(`../lib/${name}/${name}`), mode: 0o777, modified: 0, bytes: Vector.new() },
        fileEntry(&`usr/share/applications/${id}.desktop`, 0o644, desktopFile(manifest)?.bytes()),
    ]);
    for (const size of [16 as usize, 24, 32, 48, 64, 128, 256, 512]) {
        if (*size > build.icon.width) { continue; }
        tree.push(fileEntry(&`usr/share/icons/hicolor/${*size}x${*size}/apps/${id}.png`, 0o644, &build.icon.resized(*size).encode()));
    }
    if (!manifest.gui.files.isEmpty()) { tree.push(fileEntry(&`usr/share/mime/packages/${id}.xml`, 0o644, typesOf(manifest).bytes())); }
    for (const entry of resourceEntries(build, &`usr/lib/${name}/`)?.intoIterator()) { tree.push(entry); }
    return Ok(tree);
}

// The type of a kind of file, or one of its own for the program.
function typeOf(manifest: &Manifest, index: usize): String {
    const file = &manifest.gui.files[index];
    if (!file.type.isEmpty()) { return file.type.clone(); }
    return `application/x-${manifest.package}-${file.extensions.get(0).map((text) => text.asStr()) ?? "file"}`;
}

function desktopFile(manifest: &Manifest): Step<String> {
    const gui = &manifest.gui;
    const plain = (text: str): String => text.replace("\\", "\\\\").replace("\n", " ");
    let types = String.new();
    for (const scheme of &gui.schemes) { types.push(`x-scheme-handler/${scheme};`); }
    for (const i of 0..gui.files.length) { types.push(`${typeOf(manifest, i)};`); }
    let text = `[Desktop Entry]
Type=Application
Name=${plain(&gui.name)}
Exec=/usr/bin/${manifest.package}${types.isEmpty() ? "" : " %U"}
Icon=${gui.identifier}
Categories=${categoryOf(&gui.category)?.linux};
StartupWMClass=${gui.identifier}
Terminal=false
`;
    if (!manifest.description.isEmpty()) { text.push(`Comment=${plain(&manifest.description)}\n`); }
    if (!types.isEmpty()) { text.push(`MimeType=${types}\n`); }
    return Ok(text);
}

function typesOf(manifest: &Manifest): String {
    let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<mime-info xmlns=\"http://www.freedesktop.org/standards/shared-mime-info\">\n".toString();
    for (const (i, file) of manifest.gui.files.iterate().enumerate()) {
        text.push(`  <mime-type type="${escapeXml(&typeOf(manifest, i))}">\n    <comment>${escapeXml(&file.name)}</comment>\n`);
        for (const extension of &file.extensions) { text.push(`    <glob pattern="*.${escapeXml(extension)}"/>\n`); }
        text.push("  </mime-type>\n");
    }
    text.push("</mime-info>\n");
    return text;
}

// The newest version of the C library that a program asks for.
function neededLibrary(program: []u8): String {
    const mark = "GLIBC_2.".bytes();
    let best: u32 = 17;
    let i: usize = 0;
    while (i + mark.length < program.length) {
        if (program[i] == 'G' && program[i..].startsWith(mark)) {
            let (at, number) = (i + mark.length, 0 as u32);
            while (at < program.length && program[at] >= '0' && program[at] <= '9' && number < 1000) {
                number = number * 10 + (program[at] - '0') as u32;
                at += 1;
            }
            best = best.max(number);
        }
        i += 1;
    }
    return `2.${best}`;
}

// The packages of Debian

function makeDebian(build: &mut Build, tree: []Entry): Step<void> {
    const manifest = &build.project.manifest;
    const name = manifest.package.replace("_", "-");
    const processor = build.processor == "x86_64" ? "amd64" : "arm64";
    let size: usize = 0;
    let files = Vector<Entry>.new();
    let folders = Vector<String>.new();
    for (const entry of tree) {
        // Every directory comes before what is inside.
        for (const (i, byte) of entry.name.bytes().iterate().enumerate()) {
            if (*byte != '/') { continue; }
            const folder = `./${entry.name[..i + 1]}`;
            if (folders.contains(&folder)) { continue; }
            files.push(Entry { name: folder.clone(), kind: EntryKind.Directory, mode: 0o755, modified: 0, bytes: Vector.new() });
            folders.push(folder);
        }
        if (entry.kind == EntryKind.Directory) { continue; }
        let own = entry.clone();
        own.name = `./${entry.name}`;
        files.push(own);
        size += entry.bytes.length;
    }
    let needed = `libc6 (>= ${neededLibrary(&load(&build.program)?)}), libwebkit2gtk-4.1-0 | libwebkit2gtk-4.0-37`;
    for (const more of &manifest.gui.linux.deb) { needed.push(`, ${more}`); }
    const summary = manifest.description.isEmpty() ? manifest.gui.name.asStr() : manifest.description.asStr();
    let control = `Package: ${name}
Version: ${debianVersion(&manifest.version)}
Architecture: ${processor}
Maintainer: ${manifest.gui.publisher}
Installed-Size: ${size / 1024 + 1}
Depends: ${needed}
Recommends: libayatana-appindicator3-1, libsecret-1-0
Section: ${categoryOf(&manifest.gui.category)?.section}
Priority: optional
`;
    if (!manifest.homepage.isEmpty()) { control.push(`Homepage: ${manifest.homepage}\n`); }
    control.push(`Description: ${summary.replace("\n", " ")}\n`);
    const large = "the program is too large for a package".toString();
    const about = packTar(&[fileEntry("./control", 0o644, control.bytes())]) ?? return Err(large);
    const content = packTar(&files) ?? return Err(large);
    let out = Vector.from("!<arch>\n".bytes());
    addMember(&mut out, "debian-binary", "2.0\n".bytes());
    addMember(&mut out, "control.tar.gz", &gzip(&about));
    addMember(&mut out, "data.tar.gz", &gzip(&content));
    const path = build.fileFor(".deb");
    save(&path, &out)?;
    build.add(&path, Some(&`linux-${build.processor}-deb`));
    return Ok();
}

// "1.0.0-beta.1" comes before "1.0.0", which "~" says in the packages of Debian.
function debianVersion(version: str): String { return version.replace("-", "~"); }

// One file of an archive in the format of ar.
function addMember(out: &mut Vector<u8>, name: str, bytes: []u8): void {
    out.append(`${name.padEnd(16)}${"0".padEnd(12)}${"0".padEnd(6)}${"0".padEnd(6)}${"100644".padEnd(8)}${`${bytes.length}`.padEnd(10)}\`\n`.bytes());
    out.append(bytes);
    if (bytes.length % 2 == 1) { out.push('\n'); }
}

// The packages of Fedora, which only their own program can make

function makeFedora(build: &mut Build, tree: []Entry): Step<void> {
    const manifest = &build.project.manifest;
    const here = currentDirectory().mapErr((error) => `${error}`)?;
    const root = `${here}/${OUTPUT}/rpm`;
    extractEntries(tree, &`${root}/tree`).mapErr((error) => `cannot copy the files for the package: ${error}`)?;
    let list = String.new();
    for (const entry of tree) { if (entry.kind != EntryKind.Directory) { list.push(`"/${entry.name}"\n`); } }
    let needed = "Requires: (webkit2gtk4.1 or webkit2gtk3 or libwebkit2gtk-4_1-0)\nRecommends: (libayatana-appindicator-gtk3 or libappindicator-gtk3)\n".toString();
    for (const more of &manifest.gui.linux.rpm) { needed.push(`Requires: ${more}\n`); }
    const summary = manifest.description.isEmpty() ? manifest.gui.name.asStr() : manifest.description.asStr();
    const processor = build.processor == "x86_64" ? "x86_64" : "aarch64";
    const plain = (text: str): String => text.replace("%", "%%").replace("\n", " ");
    const spec = `Name: ${manifest.package}
Version: ${debianVersion(&manifest.version)}
Release: 1
Summary: ${plain(summary)}
License: ${manifest.license.isEmpty() ? "Unspecified" : manifest.license.asStr()}
${manifest.homepage.isEmpty() ? "" : `URL: ${manifest.homepage}\n`.asStr()}${needed}AutoReqProv: no

%description
${plain(summary)}

%install
mkdir -p %{buildroot}
cp -a "${root}/tree/." %{buildroot}/

%files
${list}`;
    save(&`${root}/package.spec`, spec.bytes())?;
    let command = Command.new("rpmbuild");
    const (top, target) = (`_topdir ${root}/work`, `${processor}-linux`);
    for (const word of ["-bb", "--target", target.asStr(), "--define", top.asStr(), "--define", "debug_package %{nil}", "--define", "_build_id_links none", "--define", "__os_install_post %{nil}"]) {
        command.arg(*word);
    }
    command.arg(&`${root}/package.spec`);
    const _ = quietly(&mut command, "rpmbuild")?;
    const path = build.fileFor(".rpm");
    let walk = walkDirectory(&`${root}/work/RPMS`);
    while (walk.next() is Some(Ok(entry))) {
        if (entry.path.endsWith(".rpm")) { rename(&entry.path, &path).mapErr((error) => `cannot move the package: ${error}`)?; }
    }
    const _ = removeTree(&root);
    if (!exists(&path)) { return Err("rpmbuild made no package".toString()); }
    build.add(&path, Some(&`linux-${build.processor}-rpm`));
    return Ok();
}

// A directory that runs from anywhere
function makeArchive(build: &mut Build): Step<void> {
    const manifest = &build.project.manifest;
    const root = `${manifest.package}-${manifest.version}`;
    let entries = Vector.of([
        fileEntry(&`${root}/${manifest.package}`, 0o755, &load(&build.program)?), fileEntry(&`${root}/icon.png`, 0o644, &build.icon.resized(build.icon.width.min(512)).encode()),
    ]);
    for (const entry of resourceEntries(build, &`${root}/`)?.intoIterator()) { entries.push(entry); }
    const path = build.fileFor(".tar.gz");
    save(&path, &gzip(&(packTar(&entries) ?? return Err("the program is too large for an archive".toString()))))?;
    build.add(&path, Some(&`linux-${build.processor}`));
    return Ok();
}

test "files for Linux" {
    const manifest = Manifest.parse("[package]\nname = \"notes\"\n[gui]\nname = \"Notes\"\nidentifier = \"com.example.notes\"\nschemes = [\"notes\"]\n[[gui.files]]\nname = \"Note & more\"\nextensions = [\"note\"]\n").expect("read");
    const text = desktopFile(&manifest).expect("write");
    assert(text.contains("Exec=/usr/bin/notes %U\n") && text.contains("MimeType=x-scheme-handler/notes;application/x-notes-note;\n"));
    assert(typesOf(&manifest).contains("<comment>Note &amp; more</comment>\n    <glob pattern=\"*.note\"/>"));
    assert(neededLibrary("..GLIBC_2.4..GLIBC_2.34.GLIBC_2.17".bytes()) == "2.34");
    let member = Vector<u8>.new();
    addMember(&mut member, "a", "x".bytes());
    assert(member.length == 62);
}
