// The command `gui build`: pages, program, and what this system installs.
import { decode as fromBase64, encode as toBase64 } from "std/base64";
import { SigningKey } from "std/crypto";
import {
    createDirectories, exists, FileKind, isDirectory, metadata, readBytes, readLink, readText, removeTree, walkDirectory, writeBytes,
    writeText,
} from "std/fs";
import { Sha256 } from "std/hash";
import { encode as toHex } from "std/hex";
import { Json } from "std/json";
import { IoError, System, system } from "std/os";
import { directory, fileName, join } from "std/path";
import { environment } from "std/process";
import { Entry, EntryKind } from "std/tar";
import { signedText, UpdateFile, UpdateList } from "../update.dm";
import { bundleLinux } from "./linux.dm";
import { bundleMac } from "./macos.dm";
import { Picture } from "./png.dm";
import { doom, must, Project, say, shell, Step } from "./project.dm";
import { bundleWindows } from "./windows.dm";

// Where finished files go.
export const OUTPUT = "target/bundle";
// The variable with the secret key for updates.
export const KEY = "DOOM_GUI_KEY";

export struct Build {
    project: Project;
    icon: Picture;
    // The program, without anything around it.
    program: String;
    // "arm64" or "x86_64"
    processor: String;
    // The files for others, and for which kind of update each one is.
    files: Vector<(String, String | null)>;

    function name(self: &Build): str { return &self.project.manifest.package; }

    // The name of a file for others, such as "notes-1.2.0-arm64.dmg".
    function fileFor(self: &Build, ending: str): String {
        return `${OUTPUT}/${self.name()}-${self.project.manifest.version}-${self.processor}${ending}`;
    }

    function add(self: &mut Build, path: str, update: str | null): void {
        self.files.push((path.toString(), update.map((name) => name.toString())));
        say(`wrote ${path}`);
    }
}

// Make everything for this system.
export function bundle(project: Project, processor: str): Step<void> {
    const icon = project.icon()?;
    const key = signingKey(&project)?;
    makePages(&project)?;
    // Files of an older version would look as if they belonged to this one.
    if (exists(OUTPUT)) { removeTree(OUTPUT).mapErr((error) => `cannot empty '${OUTPUT}': ${error}`)?; }
    createDirectories(OUTPUT).mapErr((error) => `cannot create '${OUTPUT}': ${error}`)?;
    let build = Build { project: project, icon: icon, program: String.new(), processor: processor.toString(), files: Vector.new() };
    if (system() == System.MacOs) {
        bundleMac(&mut build)?;
    } else if (system() == System.Windows) {
        bundleWindows(&mut build)?;
    } else {
        bundleLinux(&mut build)?;
    }
    return describe(&build, key);
}

// Let the tool for the pages do its work.
function makePages(project: &Project): Step<void> {
    const web = &project.manifest.gui.web;
    project.prepare()?;
    if (!web.build.isEmpty()) { must(&mut shell(&web.build, &web.directory), &web.build)?; }
    if (project.hasTool() && !exists(&`${web.output}/index.html`)) { return Err(`there is no '${web.output}/index.html' after building the pages`); }
    return Ok();
}

// Compile the program, optimized.
export function compile(build: &mut Build, path: str, more: []str): Step<void> {
    createDirectories(directory(path)).mapErr((error) => `cannot create '${path}': ${error}`)?;
    let command = doom();
    for (const word of ["build", "--release", "-o", path]) { command.arg(*word); }
    for (const word of more) { command.arg(*word); }
    must(&mut command, "doom build --release")?;
    build.program = path.toString();
    return Ok();
}

export function save(path: str, bytes: []u8): Step<void> {
    createDirectories(directory(path)).mapErr((error) => `cannot create '${path}': ${error}`)?;
    return writeBytes(path, bytes).mapErr((error) => `cannot write '${path}': ${error}`);
}

export function load(path: str): Step<Vector<u8>> { return readBytes(path).mapErr((error) => `cannot read '${path}': ${error}`); }

// Files and directories from the setting `resources`, by their names in the bundle.
export function resourceEntries(build: &Build, prefix: str): Step<Vector<Entry>> {
    let entries = Vector<Entry>.new();
    for (const path of &build.project.manifest.gui.resources) {
        if (!exists(path)) { return Err(`the resource '${path}' does not exist`); }
        const name = `${prefix}${fileName(path)}`;
        if (isDirectory(path)) { entries.append(entriesOf(path, &name)?.intoIterator().collect()); } else { entries.push(entryOf(path, &name)?); }
    }
    return Ok(entries);
}

// A directory with everything inside of it.
export function entriesOf(root: str, name: str): Step<Vector<Entry>> {
    let entries = Vector.of([entryOf(root, name)?]);
    let walk = walkDirectory(root);
    while (walk.next() is Some(item)) {
        const path = item.mapErr((error) => `cannot read '${root}': ${error}`)?.path;
        const inner = (path.stripPrefix(root) ?? path.asStr()).replace("\\", "/");
        entries.push(entryOf(&path, &`${name}${inner}`)?);
    }
    return Ok(entries);
}

function entryOf(path: str, name: str): Step<Entry> {
    const failed = (error: IoError): String => `cannot read '${path}': ${error}`;
    if (readLink(path) is Ok(target)) {
        return Ok(Entry { name: name.toString(), kind: EntryKind.Link(target), mode: 0o777, modified: 0, bytes: Vector.new() });
    }
    const info = metadata(path).mapErr(failed)?;
    const isFolder = info.kind == FileKind.Directory;
    const mode: u32 = isFolder || (info.mode & 0o100) != 0 ? 0o755 : 0o644;
    return Ok(Entry {
        name: name.toString(), kind: isFolder ? EntryKind.Directory : EntryKind.File, mode: mode, modified: (info.modified / 1000000000) as u64,
        bytes: isFolder ? Vector.new() : readBytes(path).mapErr(failed)?,
    });
}

// Updates

function signingKey(project: &Project): Step<SigningKey | null> {
    if (&project.manifest.gui.updates is Some(settings)) {
        const text = environment(KEY).filter((text) => !text.isEmpty()) ?? return Ok(null);
        const key = keyFrom(&text)?;
        if (toBase64(&key.publicKey()) != settings.key) { return Err(`the key in ${KEY} does not belong to the one in [gui.updates]`); }
        return Ok(Some(key));
    }
    return Ok(null);
}

export function keyFrom(text: str): Step<SigningKey> {
    const bytes = fromBase64(text.trim()).filter((bytes) => bytes.length == 32) ?? return Err(`${KEY} is no key from 'gui key'`);
    let secret: [u8; 32] = [0; 32];
    (&mut secret).copyFrom(&bytes);
    return Ok(SigningKey.fromSecret(&secret));
}

// Write what a program needs to know to update itself to this version.
function describe(build: &Build, key: SigningKey | null): Step<void> {
    const manifest = &build.project.manifest;
    if (manifest.gui.updates.isNone()) { return Ok(); }
    if (key == null) { println(`${KEY} is not set, so there is no file for updates`); }
    const key = key ?? return Ok();
    let platforms = Map<String, UpdateFile>.new();
    for (const (path, name) of &build.files) {
        const platform = name.clone() ?? continue;
        const bytes = load(path)?;
        const sha256 = toHex(&Sha256.digest(&bytes));
        const signature = toBase64(&key.sign(signedText(&manifest.gui.identifier, &manifest.version, &platform, &sha256).bytes()));
        const _ = platforms.set(platform, UpdateFile { address: fileName(path).toString(), size: bytes.length as u64, sha256: sha256, signature: signature });
    }
    const system = match (system()) { MacOs => "macos", Windows => "windows", _ => "linux" };
    const path = `${OUTPUT}/update-${system}-${build.processor}.json`;
    writeList(&path, &UpdateList { version: manifest.version.clone(), notes: String.new(), platforms: platforms })?;
    say(`wrote ${path}`);
    return Ok();
}

function writeList(path: str, list: &UpdateList): Step<void> {
    return writeText(path, &`${list.toJson().pretty(2)}\n`).mapErr((error) => `cannot write '${path}': ${error}`);
}

// Join the files for updates of several systems into the one that programs ask for.
export function merge(paths: []String, output: str, notes: str): Step<void> {
    let all: UpdateList | null = null;
    for (const path of paths) {
        const text = readText(path).mapErr((error) => `cannot read '${path}': ${error}`)?;
        const list = Json.parse(&text).mapErr((error) => `${path}: ${error}`)?.decode<UpdateList>().mapErr((error) => `${path}: ${error}`)?;
        if (&mut all is Some(known)) {
            if (known.version != list.version) { return Err(`${path} has version ${list.version}, but another one has ${known.version}`); }
            for (const (platform, file) of &list.platforms) { const _ = known.platforms.set(platform.clone(), file.clone()); }
        } else {
            all = Some(list);
        }
    }
    let list = all ?? return Err("name the files update-*.json from 'gui build'".toString());
    list.notes = notes.toString();
    writeList(output, &list)?;
    say(`wrote ${output} for ${list.platforms.keys().map((name) => name.asStr()).collect().asSlice().join(", ")}`);
    return Ok();
}
