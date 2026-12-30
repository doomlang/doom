// Packages and users of a registry in a directory:
//
//   users.json                       names with the digests of their tokens
//   packages/NAME/index.json         what is known about the versions
//   packages/NAME/VERSION.tar.gz     the published archives
import { unpack } from "../../compiler/archive.dm";
import { describe, isPackageName } from "../../compiler/package.dm";
import {
    createDirectories, readBytes, readDirectory, readText, removeTree, setMode, writeAtomic,
} from "std/fs";
import { Sha256 } from "std/hash";
import { encode } from "std/hex";
import { Json } from "std/json";
import { id } from "std/process";
import { secureBytes } from "std/random";
import { Version } from "std/semver";
import { DateTime } from "std/time";

// A status of HTTP with an explanation.
export struct Problem implements Display {
    status: u16;
    message: String;

    function new(status: u16, message: str): Problem {
        return Problem { status: status, message: String.from(message) };
    }

    function format(self: &Problem, out: &mut String): void { out.push(&self.message); }
}

type Step<T> = Result<T, Problem>;

export function textAt(value: &Json, key: str): str {
    return (value.get(key) ?? &Json.Null).asText() ?? "";
}

export function isYanked(release: &Json): bool {
    return (release.get("yanked") ?? &Json.Null).asBool() ?? false;
}

export struct Store {
    private root: String;

    function open(root: str): Result<Store, String> {
        const store = Store { root: String.from(root) };
        createDirectories(`${root}/packages`).mapErr((error) => `cannot create '${root}/packages': ${error}`)?;
        // Left by a server that was stopped while it received a package.
        const _ = removeTree(`${root}/incoming`);
        return Ok(store);
    }

    private function directory(self: &Store, name: str): String {
        return `${self.root}/packages/${name}`;
    }

    // Users

    private function users(self: &Store): Json {
        const text = readText(`${self.root}/users.json`).ok() ?? String.new();
        return Json.parse(&text).ok() ?? Json.object();
    }

    // Create a user or a further token, and return the token. Only its digest
    // is stored.
    function addToken(self: &Store, name: str): Result<String, String> {
        if (!isPackageName(name)) { return Err(`'${name}' is not a valid name`); }
        let bytes: [u8; 32] = [0; 32];
        secureBytes(&mut bytes).mapErr((error) => `cannot create a token: ${error}`)?;
        const token = `doom_${encode(&bytes)}`;
        let all = self.users();
        let digests = (all.get(name) ?? &Json.array()).clone();
        digests.push(Json.Text(encode(&Sha256.digest(token.bytes()))));
        all.set(name, digests);
        self.saveUsers(&all)?;
        return Ok(token);
    }

    function removeUser(self: &Store, name: str): Result<void, String> {
        const all = self.users();
        if (all.get(name) == null) { return Err(`there is no user '${name}'`); }
        let rest = Json.object();
        match (&all) {
            Object(fields) => { for (const (key, value) of fields) { if (key != name) { rest.set(key, value.clone()); } } },
            _ => {},
        }
        return self.saveUsers(&rest);
    }

    private function saveUsers(self: &Store, all: &Json): Result<void, String> {
        const file = `${self.root}/users.json`;
        writeAtomic(&file, `${all}`.bytes()).mapErr((error) => `cannot write '${file}': ${error}`)?;
        const _ = setMode(&file, 0o600);
        return Ok();
    }

    // The user that a token belongs to.
    function user(self: &Store, token: str): String | null {
        const wanted = encode(&Sha256.digest(token.bytes()));
        const all = self.users();
        match (&all) {
            Object(fields) => {
                for (const (name, digests) of fields) {
                    for (const digest of digests.asArray()) { if (digest.asText() == wanted.asStr()) { return name.clone(); } }
                }
            },
            _ => {},
        }
        return null;
    }

    // Packages

    // Everything that is known about a package, versions in rising order.
    function package(self: &Store, name: str): Json | null {
        if (!isPackageName(name)) { return null; }
        return Json.parse(&(readText(`${self.directory(name)}/index.json`).ok()?)).ok();
    }

    function names(self: &Store): Vector<String> {
        let names = readDirectory(`${self.root}/packages`).ok() ?? Vector<String>.new();
        names.sort();
        return names;
    }

    function archive(self: &Store, name: str, version: str): Vector<u8> | null {
        if (!isPackageName(name) || Version.parse(version) == null) { return null; }
        return readBytes(`${self.directory(name)}/${version}.tar.gz`).ok();
    }

    // Accept a new version from a user. The first one who publishes a name
    // owns it.
    function publish(self: &Store, user: str, name: str, version: str, bytes: []u8): Step<void> {
        const parsed = Version.parse(version);
        if (!isPackageName(name) || parsed == null) { return Err(Problem.new(400, "the name or the version is not valid")); }
        const known = self.package(name);
        const isNew = known == null;
        if (isNew) { self.requireFree(name)?; } else { requireOwner(&known!, user)?; }
        let index = known ?? Json.object();
        const versions = (index.get("versions") ?? &Json.array()).clone();
        for (const item of versions.asArray()) {
            // Versions that only differ in build metadata are the same.
            if (Version.parse(textAt(item, "version"))!.compare(&parsed!) == 0) {
                return Err(Problem.new(409, `version ${version} is already published`));
            }
        }
        const work = `${self.root}/incoming/${id()}`;
        const _ = removeTree(&work);
        const inspected = inspect(&work, name, version, bytes);
        const _ = removeTree(&work);
        let (release, about) = inspected?;
        release.set("size", Json.Int(bytes.length as i64));
        release.set("publisher", Json.from(user));

        const directory = self.directory(name);
        const file = `${directory}/${version}.tar.gz`;
        const failed = (error: IoError): Problem => {
            printError(`error: cannot store '${file}': ${error}`);
            return Problem.new(500, "the package cannot be stored");
        };
        createDirectories(&directory).mapErr(failed)?;
        writeAtomic(&file, bytes).mapErr(failed)?;

        let all = Vector<Json>.from(versions.asArray());
        all.push(release);
        all.sortBy((a, b) => Version.parse(textAt(a, "version"))!.compare(&Version.parse(textAt(b, "version"))!));
        // The newest version describes the package.
        const isNewest = textAt(&all[all.length - 1], "version") == version;
        if (isNew) {
            let owners = Json.array();
            owners.push(Json.from(user));
            index.set("name", Json.from(name));
            index.set("owners", owners);
        }
        if (isNewest) {
            for (const key of ["description", "license", "repository", "readme"]) {
                index.set(*key, Json.from(textAt(&about, *key)));
            }
        }
        let list = Json.array();
        for (const item of all.intoIterator()) { list.push(item); }
        index.set("versions", list);
        return self.save(name, &index);
    }

    private function save(self: &Store, name: str, index: &Json): Step<void> {
        const file = `${self.directory(name)}/index.json`;
        return writeAtomic(&file, `${index}`.bytes()).mapErr((error) => {
            printError(`error: cannot write '${file}': ${error}`);
            return Problem.new(500, "the package cannot be stored");
        });
    }

    // Names that only differ in '-' and '_' are easy to confuse.
    private function requireFree(self: &Store, name: str): Step<void> {
        const plain = name.replace("_", "-");
        for (const other of self.names().intoIterator()) {
            if (other.replace("_", "-") == plain) { return Err(Problem.new(409, `the name is too similar to '${other}'`)); }
        }
        return Ok();
    }

    function setYanked(self: &Store, user: str, name: str, version: str, yanked: bool): Step<void> {
        let index = self.package(name).okOr(Problem.new(404, "there is no such package"))?;
        requireOwner(&index, user)?;
        let found = false;
        let list = Json.array();
        for (const item of (index.get("versions") ?? &Json.array()).asArray()) {
            let own = item.clone();
            if (textAt(item, "version") == version) {
                own.set("yanked", Json.Bool(yanked));
                found = true;
            }
            list.push(own);
        }
        if (!found) { return Err(Problem.new(404, "there is no such version")); }
        index.set("versions", list);
        return self.save(name, &index);
    }

    function setOwner(self: &Store, user: str, name: str, other: str, isOwner: bool): Step<void> {
        let index = self.package(name).okOr(Problem.new(404, "there is no such package"))?;
        requireOwner(&index, user)?;
        if (isOwner && self.users().get(other) == null) { return Err(Problem.new(404, `there is no user '${other}'`)); }
        let owners = Json.array();
        for (const item of index.get("owners")!.asArray()) { if (item.asText() != other) { owners.push(item.clone()); } }
        if (isOwner) { owners.push(Json.from(other)); }
        if (owners.asArray().isEmpty()) { return Err(Problem.new(409, "a package needs an owner")); }
        index.set("owners", owners);
        return self.save(name, &index);
    }

    // Packages that contain every word, best matches first. Without words,
    // those that were published last.
    function search(self: &Store, query: str, limit: usize): Vector<Json> {
        const words = query.toLowerAscii().split(" ").filter((word) => !word.isEmpty()).map((word) => word.toString()).collect();
        let ranked = Vector<(i64, Json)>.new();
        for (const name of self.names().intoIterator()) {
            const index = self.package(&name);
            if (index == null) { continue; }
            const newest = newestVersion(&index!);
            if (newest == null) { continue; }
            const about = textAt(&index!, "description").toLowerAscii();
            const isFound = words.iterate().every((word) => name.contains(word) || about.contains(word));
            if (!isFound) { continue; }
            const published = (newest!.get("published") ?? &Json.Null).asInt() ?? 0;
            const score = words.isEmpty() ? published : name == query ? 100 : words.iterate().filter((word) => name.contains(*word)).count() as i64;
            let item = Json.object();
            item.set("name", Json.from(&name));
            item.set("version", Json.from(textAt(newest!, "version")));
            item.set("description", Json.from(textAt(&index!, "description")));
            ranked.push((score, item));
        }
        ranked.sortBy((a, b) => b.0.compare(&a.0));
        return ranked.intoIterator().take(limit).map((item) => item.1.clone()).collect();
    }
}

// The highest version that was not taken back.
export function newestVersion(index: &Json): (&Json) | null {
    let best: (&Json) | null = null;
    for (const item of (index.get("versions") ?? &Json.Null).asArray()) { if (!isYanked(item)) { best = item; } }
    return best;
}

function requireOwner(index: &Json, user: str): Step<void> {
    const owners = (index.get("owners") ?? &Json.Null).asArray();
    const isOwner = owners.iterate().some((owner) => owner.asText() == user);
    return isOwner ? Ok() : Err(Problem.new(403, "the package belongs to somebody else"));
}

// Unpack an archive and check that it holds the package that it should.
// Returns what is stored about the version and about the package.
function inspect(work: str, name: str, version: str, bytes: []u8): Step<(Json, Json)> {
    const wrong = (message: String): Problem => Problem.new(400, &message);
    const digest = unpack(bytes, work).mapErr(wrong)?;
    // Paths of the server do not belong into messages.
    let about = describe(work).mapErr((message) => Problem.new(400, &message.replace(`${work}/`, "")))?;
    if (textAt(&about, "name") != name || textAt(&about, "version") != version) {
        return Err(Problem.new(400, `the archive contains '${textAt(&about, "name")}' ${textAt(&about, "version")}`));
    }
    let release = Json.object();
    release.set("version", Json.from(version));
    release.set("checksum", Json.Text(digest));
    release.set("published", Json.Int(DateTime.now().unixSeconds()));
    release.set("yanked", Json.Bool(false));
    release.set("dependencies", about.get("dependencies")!.clone());
    for (const file of ["README.md", "readme.md"]) {
        const text = readText(`${work}/${file}`).ok();
        if (text != null) {
            about.set("readme", Json.Text(text!));
            break;
        }
    }
    return Ok((release, about));
}

import { IoError } from "std/os";
import { printError } from "std/io";
