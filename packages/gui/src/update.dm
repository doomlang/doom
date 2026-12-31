// New versions of the program, which come from a server and carry a signature.
import { decode as fromBase64, encode as toBase64 } from "std/base64";
import { gunzip, gzip } from "std/compress";
import { checkSignature, SigningKey } from "std/crypto";
import {
    createDirectories, createTemporaryDirectory, exists, File, readBytes, readDirectory, removeTree, rename, writeBytes,
} from "std/fs";
import { Sha256 } from "std/hash";
import { encode as toHex } from "std/hex";
import { AsyncClient, Client, Request } from "std/http";
import { FromJson, ToJson } from "std/json";
import { IoError, System, system } from "std/os";
import { directory, fileName } from "std/path";
import { Command, executablePath, id, Stream } from "std/process";
import { Version } from "std/semver";
import { Entry, extractTar, packTar } from "std/tar";
import { resolveUri, Uri } from "std/uri";
import { run } from "std/async";
import { fromC } from "std/c";
import { IS_LEAVING } from "./instance.dm";
import { UpdateSettings } from "./manifest.dm";
import { doom_gui_processor } from "./native.dm";

// The largest program that `install` takes.
const LIMIT: usize = 2 << 30;

// A version that is newer than this one.
export struct Update implements Clone, ToJson {
    version: String;
    notes: String;
    // Bytes to download.
    size: u64;
    private file: UpdateFile;
}

// What the file with the versions says about each system.
export struct UpdateFile implements Clone, FromJson, ToJson {
    // Starts at the place of the file with the versions, if it is not a whole one.
    address: String;
    size: u64;
    sha256: String;
    signature: String;
}

// The file with the versions.
export struct UpdateList implements Clone, FromJson, ToJson {
    version: String;
    notes: String = String.new();
    platforms: Map<String, UpdateFile>;
}

// What the author signs. The names of the program and the system are part of it, so
// that nobody can pass off one file as another.
export function signedText(identifier: str, version: str, platform: str, sha256: str): String {
    return `doom-gui-update\n${identifier}\n${version}\n${platform}\n${sha256}\n`;
}

// Finds, checks, and installs new versions. These functions wait for the network, so
// call them on another thread or in `handleInBackground`.
//
//     const updater = Arc.new(app.updater());
//     app.handleInBackground("update", move (_: Json): Result<bool, String> => {
//         const update = updater.get().check()? ?? return Ok(false);
//         updater.get().install(&update, (percent) => {})?;
//         return Ok(true);
//     });
export struct Updater {
    private identifier: String;
    private version: String;
    private settings: UpdateSettings;

    function new(identifier: str, version: str, settings: &UpdateSettings): Updater {
        return Updater { identifier: identifier.toString(), version: version.toString(), settings: settings.clone() };
    }

    // The newest version, or null when this is it.
    function check(self: &Updater): Result<Update | null, String> {
        if (!isSafe(&self.settings.address)) { return Err("the address for updates must start with https://".toString()); }
        let client = Client.new();
        const response = client.get(&self.settings.address).mapErr((error) => `cannot look for updates: ${error}`)?;
        // Before the first release, there is nothing.
        if (response.status == 404) { return Ok(null); }
        if (response.status != 200) { return Err(`cannot look for updates: the server answered with ${response.status}`); }
        const list = response.decode<UpdateList>().mapErr((error) => `cannot read the list of versions: ${error}`)?;
        return self.newest(&list, &platform());
    }

    private function newest(self: &Updater, list: &UpdateList, platform: str): Result<Update | null, String> {
        const next = Version.parse(&list.version) ?? return Err(`'${list.version}' is not a version`);
        const own = Version.parse(&self.version) ?? return Err(`'${self.version}' is not a version`);
        // A server cannot bring back an old version with its mistakes.
        if (next.compare(&own) <= 0) { return Ok(null); }
        const file = list.platforms.get(platform) ?? return Ok(null);
        const text = signedText(&self.identifier, &list.version, platform, &file.sha256);
        const (key, signature) = (fromBase64(&self.settings.key) ?? Vector.new(), fromBase64(&file.signature) ?? Vector.new());
        if (!checkSignature(&key, text.bytes(), &signature)) { return Err("the update has no valid signature".toString()); }
        let known = file.clone();
        known.address = resolveUri(&self.settings.address, &file.address).okOr("the update has no valid address".toString())?;
        if (!isSafe(&known.address)) { return Err("the update has no safe address".toString()); }
        return Ok(Some(Update { version: list.version.clone(), notes: list.notes.clone(), size: file.size, file: known }));
    }

    // Download the update and put it in the place of this program. Then call
    // `restart` of `App` or `Remote`. The function hears how many percent have
    // arrived. Linux asks for the password of an administrator if a package of the
    // system has to change.
    function install(self: &Updater, update: &Update, listen: (u32) => void): Result<void, String> {
        const folder = createTemporaryDirectory("update-").mapErr((error) => `cannot save the update: ${error}`)?;
        const name = fileName(&update.file.address);
        const file = `${folder}/${name[..name.indexOf("?") ?? name.length]}`;
        const fetched = self.fetch(update, &file, listen);
        const result = fetched.isOk() ? put(&file, &platform()) : fetched;
        // The setup of Windows still needs its file.
        if (!IS_LEAVING.load()) { const _ = removeTree(&folder); }
        return result;
    }

    private function fetch(self: &Updater, update: &Update, path: str, listen: (u32) => void): Result<void, String> {
        if (update.size as usize > LIMIT) { return Err("the update is too large".toString()); }
        const client = AsyncClient.new();
        const uri = Uri.parse(&update.file.address) ?? return Err("the update has no valid address".toString());
        const request = Request.new("GET", &`${uri.path}${uri.query.map((query) => `?${query}`) ?? String.new()}`);
        let download = run(client.download(&update.file.address, request)).mapErr((error) => `cannot download the update: ${error}`)?;
        if (download.response.status != 200) { return Err(`cannot download the update: the server answered with ${download.response.status}`); }
        let file = File.create(path).mapErr((error) => `cannot save the update: ${error}`)?;
        let hash = Sha256.new();
        let (count, last) = (0 as u64, 0 as u32);
        while (run(download.next()).mapErr((error) => `cannot download the update: ${error}`)? is Some(part)) {
            count += part.length as u64;
            if (count > update.size) { break; }
            hash.update(&part);
            file.write(&part).mapErr((error) => `cannot save the update: ${error}`)?;
            const percent = (count * 100 / update.size.max(1)) as u32;
            if (percent != last) { listen(percent); }
            last = percent;
        }
        file.close().mapErr((error) => `cannot save the update: ${error}`)?;
        const isWhole = count == update.size && toHex(&hash.finish()) == update.file.sha256;
        return isWhole ? Ok() : Err("the update is damaged".toString());
    }
}

function isSafe(address: str): bool {
    return ["https://", "http://127.0.0.1:", "http://localhost:"].some((start) => address.startsWith(*start));
}

export function processor(): String { return unsafe { fromC(doom_gui_processor()) } ?? String.new(); }

// The system, the processor, and on Linux the kind of installation, such as
// "linux-x86_64-deb".
export function platform(): String {
    const processor = processor();
    if (system() == System.MacOs) { return `macos-${processor}`; }
    if (system() == System.Windows) { return `windows-${processor}`; }
    const path = executablePath().ok() ?? String.new();
    if (!path.startsWith("/usr/")) { return `linux-${processor}`; }
    return `linux-${processor}-${exists("/var/lib/dpkg/status") ? "deb" : "rpm"}`;
}

// Put a downloaded file in the place of this program.
function put(file: str, platform: str): Result<void, String> {
    const path = executablePath().mapErr((error) => `cannot find the program: ${error}`)?;
    if (platform.startsWith("windows")) { return startSetup(file); }
    if (platform.endsWith("-deb")) { return asAdministrator(["dpkg", "-i", file]); }
    if (platform.endsWith("-rpm")) { return asAdministrator(["rpm", "-U", file]); }
    if (!platform.startsWith("macos")) { return unpackOver(file, directory(&path)); }
    const bundle = directory(directory(directory(&path)));
    if (!bundle.endsWith(".app")) { return Err("the program is not in a bundle".toString()); }
    // macOS runs programs from a place of its own until somebody moves them.
    if (bundle.contains("/AppTranslocation/")) { return Err("move the program to the applications first".toString()); }
    return replaceBundle(file, bundle);
}

// The setup waits until this program has ended.
function startSetup(file: str): Result<void, String> {
    let command = Command.new(file);
    command.arg("/S");
    command.arg(`/wait=${id()}`);
    command.stdin(Stream.Discard);
    const _ = command.spawn().mapErr((error) => `cannot start the setup: ${error}`)?;
    IS_LEAVING.store(true);
    return Ok();
}

function asAdministrator(words: []str): Result<void, String> {
    let command = Command.new("pkexec");
    for (const word of words) { command.arg(*word); }
    command.stdin(Stream.Discard);
    const status = command.run().mapErr((error) => `cannot ask for the password: ${error}`)?;
    return status == 0 ? Ok() : Err(`the update was not installed, '${words[0]}' ended with status ${status}`);
}

function unpack(file: str, folder: str): Result<String, String> {
    const packed = readAll(file)?;
    const bytes = gunzip(&packed, LIMIT).mapErr((error) => `cannot unpack the update: ${error}`)?;
    extractTar(&bytes, folder).mapErr((error) => `cannot unpack the update: ${error}`)?;
    const names = readDirectory(folder).mapErr((error) => `${error}`)?;
    return names.length == 1 ? Ok(`${folder}/${names[0]}`) : Err("the update has an unknown form".toString());
}

function readAll(file: str): Result<Vector<u8>, String> {
    return readBytes(file).mapErr((error) => `cannot read the update: ${error}`);
}

// Exchange a bundle of macOS for the one in an archive.
function replaceBundle(file: str, bundle: str): Result<void, String> {
    const (fresh, old) = (`${bundle}.new`, `${bundle}.old`);
    const _ = removeTree(&fresh);
    const _ = removeTree(&old);
    const failed = (error: &IoError): String => `cannot replace the program: ${error}`;
    if (createDirectories(&fresh) is Err(error)) {
        // Programs of an administrator are not for everyone to change.
        return error == IoError.PermissionDenied ? replaceWithPassword(file, bundle) : Err(failed(&error));
    }
    const unpacked = match (unpack(file, &fresh)) {
        Ok(path) => path,
        Err(problem) => {
            const _ = removeTree(&fresh);
            return Err(problem);
        },
    };
    rename(bundle, &old).mapErr((error) => failed(&error))?;
    const moved = rename(&unpacked, bundle);
    // Without the new one, the old one has to come back.
    if (moved is Err(error)) {
        const _ = rename(&old, bundle);
        return Err(failed(&error));
    }
    const _ = removeTree(&old);
    const _ = removeTree(&fresh);
    return Ok();
}

function replaceWithPassword(file: str, bundle: str): Result<void, String> {
    const folder = createTemporaryDirectory("update-").mapErr((error) => `cannot unpack the update: ${error}`)?;
    const result = unpack(file, &folder).andThen((unpacked): Result<void, String> => {
        let command = Command.new("/usr/bin/osascript");
        command.arg("-e");
        command.arg("on run texts\ndo shell script \"rm -rf \" & quoted form of (item 2 of texts) & \" && cp -R \" & quoted form of (item 1 of texts) & \" \" & quoted form of (item 2 of texts) with administrator privileges\nend run");
        command.arg(&unpacked);
        command.arg(bundle);
        command.stdin(Stream.Discard);
        const status = command.run().mapErr((error) => `cannot ask for the password: ${error}`)?;
        return status == 0 ? Ok() : Err("the update was not installed".toString());
    });
    const _ = removeTree(&folder);
    return result;
}

// Exchange the files of a directory for those in an archive.
function unpackOver(file: str, target: str): Result<void, String> {
    const fresh = `${target}/.update`;
    const _ = removeTree(&fresh);
    const failed = (error: IoError): String => `cannot replace the program: ${error}`;
    createDirectories(&fresh).mapErr(failed)?;
    const unpacked = unpack(file, &fresh)?;
    for (const name of &readDirectory(&unpacked).mapErr(failed)?) {
        const (place, old) = (`${target}/${name}`, `${fresh}/${name}.old`);
        if (exists(&place)) { rename(&place, &old).mapErr(failed)?; }
        rename(&`${unpacked}/${name}`, &place).mapErr(failed)?;
    }
    const _ = removeTree(&fresh);
    return Ok();
}

test "only newer versions with a signature" {
    const key = SigningKey.fromSecret(&[7; 32]);
    const settings = UpdateSettings { address: "https://example.com/notes/latest.json".toString(), key: toBase64(&key.publicKey()) };
    const updater = Updater.new("com.example.notes", "1.2.0", &settings);
    const list = (version: str, signed: str): UpdateList => {
        const signature = toBase64(&key.sign(signedText("com.example.notes", signed, "macos-arm64", "abc").bytes()));
        let platforms = Map<String, UpdateFile>.new();
        platforms.set("macos-arm64".toString(), UpdateFile { address: "a.tar.gz".toString(), size: 3, sha256: "abc".toString(), signature: signature });
        return UpdateList { version: version.toString(), notes: String.new(), platforms: platforms };
    };
    const found = updater.newest(&list("1.10.0", "1.10.0"), "macos-arm64").expect("a list").expect("an update");
    assert(found.version == "1.10.0" && found.file.address == "https://example.com/notes/a.tar.gz");
    assert(updater.newest(&list("1.10.0", "1.10.0"), "linux-arm64").expect("a list").isNone());
    assert(updater.newest(&list("1.2.0", "1.2.0"), "macos-arm64").expect("a list").isNone());
    assert(updater.newest(&list("1.1.9", "1.1.9"), "macos-arm64").expect("a list").isNone());
    assert(updater.newest(&list("1.11.0", "1.10.0"), "macos-arm64").isErr());
}

test "put new files in the place of old ones" {
    const folder = createTemporaryDirectory("gui-update-").expect("a directory");
    const write = (name: str, text: str): void => {
        createDirectories(directory(&`${folder}/${name}`)).expect("create");
        writeBytes(&`${folder}/${name}`, text.bytes()).expect("write");
    };
    write("app/notes", "old");
    write("app/own.txt", "mine");
    write("Notes.app/Contents/old", "old");
    const pack = (names: []str): void => {
        const entries = names.map((name) => Entry.file(*name, "new".bytes()));
        writeBytes(&`${folder}/new.tar.gz`, &gzip(&packTar(&entries)!)).expect("write");
    };
    pack(["notes-2/notes", "notes-2/data/a"]);
    unpackOver(&`${folder}/new.tar.gz`, &`${folder}/app`).expect("replace");
    const read = (name: str): String => String.fromUtf8Lossy(&readBytes(&`${folder}/${name}`).expect("read"));
    assert(read("app/notes") == "new" && read("app/data/a") == "new" && read("app/own.txt") == "mine");
    pack(["Notes.app/Contents/new"]);
    replaceBundle(&`${folder}/new.tar.gz`, &`${folder}/Notes.app`).expect("replace");
    assert(read("Notes.app/Contents/new") == "new" && !exists(&`${folder}/Notes.app/Contents/old`));
    writeBytes(&`${folder}/new.tar.gz`, "no archive".bytes()).expect("write");
    assert(replaceBundle(&`${folder}/new.tar.gz`, &`${folder}/Notes.app`).isErr() && read("Notes.app/Contents/new") == "new");
    assert(readDirectory(&folder).expect("read").length == 3);
    removeTree(&folder).expect("remove");
}
