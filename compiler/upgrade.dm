// `doom upgrade`: replaces an installation with another release.
import { VERSION } from "./options.dm";
import { clear, isInteractive, show, styleOf } from "./terminal.dm";
import { gunzip } from "std/compress";
import {
    canonicalPath, createDirectory, exists, readDirectory, readText, removeTree, rename, writeAtomic,
} from "std/fs";
import { Sha256 } from "std/hash";
import { encode } from "std/hex";
import { Client, Request } from "std/http";
import { processor, System, system } from "std/os";
import { directory } from "std/path";
import { Command, environment, executablePath, id } from "std/process";
import { Version } from "std/semver";
import { Entry, extractEntries, unpackTar } from "std/tar";
import { Duration } from "std/time";
import { unpackZip } from "std/zip";

type Step<T> = Result<T, String>;

const RELEASES = "https://github.com/doomlang/doom/releases";
const INSTALLERS = "https://doom-lang.org/install";
const DOWNLOAD_LIMIT: usize = 134217728;
const CONTENT_LIMIT: usize = 1073741824;
// An upgrade needs two directories for a moment. They start like this.
const FRESH = ".upgrade-";
const OLD = ".replaced-";

// Install the newest release, or the one that is given. With `checkOnly`,
// just say whether there is a newer one.
export function upgrade(given: str, checkOnly: bool): Step<void> {
    const good = isInteractive(1) ? `${styleOf(1).good()} ` : String.new();
    const custom = environment("DOOM_DOWNLOADS") ?? String.new();
    const releases = custom.isEmpty() ? RELEASES : custom.trimEnd();
    // Say this before anything is downloaded.
    const root = checkOnly ? String.new() : installation()?;
    show("looking for releases");
    const name = given.isEmpty() ? newest(releases)? : String.from(given.stripPrefix("v") ?? given);
    clear();
    const wanted = Version.parse(&name).okOr(`'${name}' is not a version, write one such as ${VERSION}`)?;
    const order = wanted.compare(&Version.parse(VERSION)!);
    if (order == 0 || given.isEmpty() && order < 0) {
        println(`${good}doom ${VERSION} is ${given.isEmpty() ? "the newest version" : "already installed"}`);
        return Ok();
    }
    if (checkOnly) {
        println(order > 0 ? `doom ${name} is available, this is ${VERSION}. Install it with 'doom upgrade'` : `doom ${name} is older than this one, ${VERSION}`);
        return Ok();
    }
    show(&`downloading doom ${name}`);
    const files = download(releases, &name)?;
    show("installing");
    replace(&root, &name, &files)?;
    clear();
    println(`${good}doom ${VERSION} is now ${name}`);
    println(styleOf(1).dim(`${releases}/tag/v${name} tells what changed`));
    return Ok();
}

// The directory that an installer filled. It wrote down there what it did.
function installation(): Step<String> {
    const program = executablePath().andThen((path) => canonicalPath(&path)).mapErr((error) => `cannot locate this program: ${error}`)?.replace("\\", "/");
    const root = directory(directory(&program));
    if (exists(`${root}/installed`)) { return Ok(root.toString()); }
    const command = system() == System.Windows ? `irm ${INSTALLERS}.ps1 | iex` : `curl -fsSL ${INSTALLERS}.sh | sh`;
    return Err(`${program} does not come from the installer, so it is not replaced. Upgrade it the way you installed it, or run the installer:\n  ${command}`);
}

// The address of the latest release leads to its tag.
function newest(releases: str): Step<String> {
    const place = redirectOf(`${releases}/latest`)?;
    const mark = place.lastIndexOf("/tag/v");
    return mark == null ? Err(`cannot find the newest release at ${releases}`) : Ok(String.from(place[mark! + 6..]));
}

function archiveName(version: str): Step<String> {
    const machine = match (processor()) { X86_64 => "x86_64", Arm64 => "aarch64", _ => "" };
    const name = match (system()) { Linux => "linux.tar.gz", MacOs => "macos.tar.gz", Windows => "windows.zip", _ => "" };
    if (machine.isEmpty() || name.isEmpty()) { return Err(String.from("there are no releases for this system, build DOOM from source")); }
    return Ok(`doom-${version}-${machine}-${name}`);
}

// The files of a release, whose checksum is right.
function download(releases: str, version: str): Step<Vector<Entry>> {
    const name = archiveName(version)?;
    const address = `${releases}/download/v${version}/${name}`;
    const archive = fetch(&address)?;
    const sum = fetch(`${address}.sha256`)?;
    const expected = String.fromUtf8Lossy(&sum).words().next() ?? "";
    const actual = encode(&Sha256.digest(&archive));
    if (expected.toLowerAscii() != actual) {
        return Err(`the download is damaged: its checksum is ${actual} instead of ${expected}`);
    }
    const damaged = String.from("the archive of the release is damaged");
    if (name.endsWith(".zip")) { return unpackZip(&archive, CONTENT_LIMIT).ok().okOr(damaged); }
    const plain = gunzip(&archive, CONTENT_LIMIT).ok();
    return plain == null ? Err(damaged) : unpackTar(&plain!).okOr(damaged);
}

// Put a release in place of the installed one. When something fails, the old
// one stays.
function replace(root: str, version: str, files: []Entry): Step<void> {
    removeLeftovers(root);
    const fresh = `${root}/${FRESH}${id()}`;
    const old = `${root}/${OLD}${id()}`;
    createDirectory(&fresh).mapErr((error) => `cannot write to ${root}: ${error}`)?;
    const result = exchange(root, version, files, &fresh, &old);
    const _ = removeTree(&fresh);
    // Windows keeps the program that runs. The next upgrade removes it.
    const _ = removeTree(&old);
    return result;
}

function exchange(root: str, version: str, files: []Entry, fresh: str, old: str): Step<void> {
    extractEntries(files, fresh).mapErr((error) => `cannot unpack the release: ${error}`)?;
    const names = readDirectory(fresh).ok() ?? Vector<String>.new();
    if (names.length != 1) { return Err(String.from("the archive of the release has an unknown structure")); }
    const source = `${fresh}/${names[0]}`;
    const suffix = system() == System.Windows ? ".exe" : "";
    let command = Command.new(`${source}/bin/doom${suffix}`);
    command.arg("version");
    const said = command.capture([], Duration.fromSeconds(60)).ok().map((result) => String.fromUtf8Lossy(&result.stdout)) ?? String.new();
    if (!said.contains(version)) { return Err(`doom ${version} does not run on this system`); }

    const record = `${root}/installed`;
    const before = readText(&record).mapErr((error) => `cannot read '${record}': ${error}`)?;
    const parts = before.lines().map((line) => line.trim()).filter((part) => isName(*part) && exists(`${root}/${*part}`)).collect();
    let after = readDirectory(&source).mapErr((error) => `cannot read '${source}': ${error}`)?;
    after.sort();
    createDirectory(old).mapErr((error) => `cannot write to ${root}: ${error}`)?;
    let moves = Vector<(String, String)>.new();
    // A directory does not move on Windows while a program in it runs, but the
    // program itself does.
    if (!suffix.isEmpty()) { moves.push((`${root}/bin/doom.exe`, `${old}/doom.exe`)); }
    for (const part of &parts) { moves.push((`${root}/${*part}`, `${old}/${*part}`)); }
    for (const part of &after) {
        if (!parts.contains(&part.asStr()) && exists(`${root}/${part}`)) {
            return Err(`${root}/${part} does not belong to DOOM, but the new version needs its place`);
        }
        moves.push((`${source}/${part}`, `${root}/${part}`));
    }
    moveAll(&moves)?;
    return writeAtomic(&record, `${after.join("\n")}\n`.bytes()).mapErr((error) => {
        undo(&moves);
        return `cannot write '${record}': ${error}`;
    });
}

// Rename everything, or nothing.
function moveAll(moves: [](String, String)): Step<void> {
    for (const at of 0..moves.length) {
        const (from, to) = &moves[at];
        match (rename(from, to)) {
            Ok(_) => {},
            Err(error) => {
                undo(moves[..at]);
                return Err(`cannot move '${from}': ${error}`);
            },
        }
    }
    return Ok();
}

function undo(moves: [](String, String)): void {
    for (const (from, to) of moves.iterate().reverse()) { const _ = rename(to, from); }
}

// The record is a file that anybody could change, so a part stays inside.
function isName(part: str): bool {
    return !part.isEmpty() && part != "." && part != ".." && !part.contains("/") && !part.contains("\\") && !part.contains(":");
}

function removeLeftovers(root: str): void {
    for (const name of readDirectory(root).ok() ?? Vector.new()) {
        if (name.startsWith(FRESH) || name.startsWith(OLD)) { const _ = removeTree(`${root}/${name}`); }
    }
}

function client(): Client {
    let client = Client.new();
    client.headers.set("User-Agent", `doom/${VERSION}`);
    client.bodyLimit = DOWNLOAD_LIMIT;
    return client;
}

function fetch(url: str): Step<Vector<u8>> {
    match (client().send(url, Request.new("GET"))) {
        Ok(response) => {
            if (response.status == 404) { return Err(`there is nothing at ${url}`); }
            return response.status == 200 ? Ok(response.body) : Err(`${url} answers with status ${response.status}`);
        },
        Err(Unsupported) => { return askCurl(["--fail", "--location", url]); },
        Err(error) => { return Err(`cannot reach ${url}: ${error}`); },
    }
}

// Where an address leads.
function redirectOf(url: str): Step<String> {
    let client = client();
    client.redirects = 0;
    match (client.send(url, Request.new("GET"))) {
        Ok(response) => { return Ok(String.from(response.headers.get("Location") ?? "")); },
        Err(Unsupported) => {},
        Err(error) => { return Err(`cannot reach ${url}: ${error}`); },
    }
    const reply = String.fromUtf8Lossy(&askCurl(["--head", url])?);
    for (const line of reply.lines()) {
        if (line.toLowerAscii().startsWith("location:")) { return Ok(String.from(line[9..].trim())); }
    }
    return Ok(String.new());
}

// For systems without std/tls.
function askCurl(arguments: []str): Step<Vector<u8>> {
    let command = Command.new("curl");
    for (const item of ["--silent", "--show-error", "--proto", "=https", "--proto-redir", "=https"]) { command.arg(*item); }
    for (const item of arguments) { command.arg(*item); }
    const done = command.capture([], Duration.fromSeconds(300)).mapErr((error) => `downloads need curl on this system: ${error}`)?;
    return done.status == 0 ? Ok(done.stdout) : Err(`cannot download: ${String.fromUtf8Lossy(&done.stderr).trim()}`);
}
