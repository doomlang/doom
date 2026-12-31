// Registries that packages are published to and downloaded from. A registry
// is a directory or the URL of a server.
import { address, token } from "./access.dm";
import { pack, unpack } from "./archive.dm";
import { cacheDirectory, describe, Graph, isPackageName, packageFiles } from "./package.dm";
import { ask, isRemote, textAt } from "./requests.dm";
import { printWarning, show } from "./terminal.dm";
import {
    copyFile, createDirectories, exists, isDirectory, readDirectory, removeTree, rename, writeAtomic,
} from "std/fs";
import { Sha256 } from "std/hash";
import { encode } from "std/hex";
import { Json } from "std/json";
import { IoError } from "std/os";
import { directory } from "std/path";
import { id } from "std/process";
import { Requirement, Version } from "std/semver";
import { encodeComponent } from "std/uri";

type Step<T> = Result<T, String>;

struct Release {
    version: Version;
    yanked: bool;
    checksum: String;
    // Why nobody should use it, or null.
    warning: String | null;
}

// What a registry says about one package.
struct Entry {
    // Another name than the one that was asked for, after a package got it.
    name: String;
    releases: Vector<Release>;
    about: Json;

    // The version behind a tag such as "beta".
    function tagged(self: &Entry, tag: str): Version | null {
        const text = tag == "latest" ? textAt(&self.about, "latest") : textAt(self.about.get("tags") ?? &Json.Null, tag);
        return Version.parse(&text);
    }

    // Tell whoever chooses or downloads a version what is wrong with it. A
    // version that is chosen and downloaded at once counts only once.
    function warn(self: &Entry, version: &Version): void {
        const name = &self.name;
        const reason = self.about.get("deprecated");
        if (reason != null) { warnOnce(`'${name}' is deprecated${because(reason!.asText() ?? "")}`); }
        for (const item of &self.releases) {
            if (item.version == *version && item.warning != null) { warnOnce(`'${name}' ${version} is deprecated${because(&item.warning!)}`); }
        }
        for (const item of (self.about.get("advisories") ?? &Json.array()).asArray()) {
            const affected = Requirement.parse(&textAt(item, "affected"));
            if (affected == null || !affected!.accepts(version)) { continue; }
            warnOnce(`'${name}' ${version} has a security problem (${textAt(item, "severity")}): ${textAt(item, "title")}`);
        }
    }
}

// What was said already.
let told: Vector<String> | null = null;

function warnOnce(message: String): void {
    unsafe {
        let known = told.take() ?? Vector.new();
        if (!known.contains(&message)) {
            printWarning(&message);
            known.push(message);
        }
        told = Some(known);
    }
}

function because(reason: str): String { return reason.isEmpty() ? String.new() : `: ${reason}`; }

function lookUp(place: str, name: str): Step<Entry> {
    let releases = Vector<Release>.new();
    if (!isRemote(place)) {
        const names = readDirectory(`${place}/${name}`).mapErr((_) => `the registry has no package '${name}'`)?;
        for (const entry of &names) {
            const version = Version.parse(entry);
            if (version != null) { releases.push(Release { version: version!, yanked: false, checksum: String.new(), warning: null }); }
        }
        return Ok(Entry { name: name.toString(), releases: releases, about: Json.object() });
    }
    const reply = ask("GET", `${place}/api/v1/packages/${name}/versions`, "", [])?;
    if (reply.status == 404) { return Err(`the registry has no package '${name}'`); }
    const about = reply.json()?;
    for (const item of (about.get("versions") ?? &Json.array()).asArray()) {
        const version = Version.parse(&textAt(item, "version"));
        if (version == null) { continue; }
        const yanked = (item.get("yanked") ?? &Json.Null).asBool() ?? false;
        const warning = item.get("deprecated").map((reason) => (reason.asText() ?? "").toString());
        releases.push(Release { version: version!, yanked: yanked, checksum: textAt(item, "checksum"), warning: warning });
    }
    const known = textAt(&about, "name");
    return Ok(Entry { name: known.isEmpty() ? name.toString() : known, releases: releases, about: about });
}

// The highest version that satisfies a requirement.
export function pickVersion(name: str, wanted: &Requirement): Step<Version> {
    const entry = lookUp(&address(), name)?;
    const best = highest(&entry, wanted);
    if (best != null) { entry.warn(&best!); }
    return best.okOr(`no version of '${name}' satisfies '${wanted}'`);
}

function highest(entry: &Entry, wanted: &Requirement): Version | null {
    let best: Version | null = null;
    for (const item of &entry.releases) {
        if (item.yanked || !wanted.accepts(&item.version)) { continue; }
        if (best == null || best! < item.version) { best = Some(item.version.clone()); }
    }
    return best;
}

// The requirement for a new dependency: everything that is compatible with the
// current version, or with the one behind a tag.
export function requirementFor(name: str, tag: str): Step<String> {
    const entry = lookUp(&address(), name)?;
    if (entry.name != name) { return Err(`'${name}' is called '${entry.name}' now, use 'doom add ${entry.name}'`); }
    let version = entry.tagged(tag.isEmpty() ? "latest" : tag);
    if (version == null && (tag.isEmpty() || tag == "latest")) { version = highest(&entry, &Requirement.parse("*")!); }
    if (version == null) { return Err(tag.isEmpty() ? `'${name}' has no version yet` : `'${name}' has no tag '${tag}'`); }
    return Ok(`^${version!}`);
}

// Copy a published version to a place where it can be built, because its files in
// the cache must not change. `version` is a requirement, a tag, or empty.
export function checkOut(name: str, version: str): Step<String> {
    const wanted = Requirement.parse(version) == null ? requirementFor(name, version)? : version.toString();
    // A whole version is that one, not a newer one that fits as well.
    const chosen = Version.parse(version) ?? pickVersion(name, &Requirement.parse(&wanted)!)?;
    const source = obtain(name, &chosen)?;
    const target = `${cacheDirectory()?}/programs/${name}`;
    const failed = (error: &IoError): String => `cannot copy '${name}' to '${target}': ${error}`;
    if (exists(&target)) { removeTree(&target).mapErr((error) => failed(&error))?; }
    let files = Vector<String>.new();
    packageFiles(&source, "", &mut files)?;
    for (const file of &files) {
        const path = `${target}/${file}`;
        createDirectories(directory(&path)).mapErr((error) => failed(&error))?;
        const _ = copyFile(`${source}/${file}`, &path).mapErr((error) => failed(&error))?;
    }
    return Ok(target);
}

// The directory with the files of a published version. Downloads stay in the
// cache.
export function obtain(name: str, version: &Version): Step<String> {
    const place = address();
    if (!isRemote(&place)) { return Ok(`${place}/${name}/${version}`); }
    const cache = `${cacheDirectory()?}/registry/${encode(Sha256.digest(place.bytes())[..8])}`;
    const target = `${cache}/${name}/${version}`;
    if (isDirectory(&target)) { return Ok(target); }
    const entry = lookUp(&place, name)?;
    const known = entry.releases.iterate().find((item) => item.version == *version);
    if (known == null) { return Err(`the registry has no version ${version} of '${name}'`); }
    entry.warn(version);
    show(`downloading ${name} ${version}`);
    const reply = ask("GET", `${place}/api/v1/packages/${name}/${version}/archive`, "", [])?;
    if (reply.status != 200) { return Err(`cannot download '${name}' ${version}: ${reply.problem()}`); }
    const work = `${cache}/tmp-${id()}`;
    const digest = unpack(&reply.body, &work);
    const isGood = match (&digest) { Ok(digest) => *digest == known!.checksum, Err(_) => false };
    if (!isGood) {
        const _ = removeTree(&work);
        digest?;
        return Err(`'${name}' ${version} does not have the checksum that the registry promises`);
    }
    createDirectories(directory(&target)).mapErr((error) => `cannot create '${target}': ${error}`)?;
    if (rename(&work, &target).isErr()) {
        const _ = removeTree(&work);
        // Another process can have been faster.
        if (!isDirectory(&target)) { return Err(`cannot create '${target}'`); }
    }
    return Ok(target);
}

// The archive of a package that others can use.
function bundle(graph: &Graph): Step<Vector<u8>> {
    const package = &graph.packages[0];
    if (package.version == null) { return Err(String.from("a published package needs a 'version'")); }
    for (const other of &graph.packages[1..]) {
        match (other.source) {
            Local => { return Err(`'${other.name}' is a local dependency, publish it first`); },
            _ => {},
        }
    }
    return pack(&package.root);
}

// Write what `doom publish` would send into a file.
export function writeArchive(graph: &Graph, output: str): Step<String> {
    const archive = bundle(graph)?;
    const package = &graph.packages[0];
    const file = output.isEmpty() ? `${package.name}-${package.version!}.tar.gz` : output.toString();
    writeAtomic(&file, &archive).mapErr((error) => `cannot write '${file}': ${error}`)?;
    return Ok(`packed ${file}, ${archive.length} bytes`);
}

// Put a package into the registry. A published version never changes.
export function publish(graph: &Graph, checkOnly: bool): Step<String> {
    const archive = bundle(graph)?;
    const package = &graph.packages[0];
    const about = describe(&package.root)?;
    const title = `'${package.name}' ${package.version!}`;
    if (checkOnly) {
        if (textAt(&about, "description").isEmpty()) { return Ok(`${title} is ready, a 'description' in doom.toml would help others`); }
        return Ok(`${title} is ready, ${archive.length} bytes`);
    }
    const place = address();
    if (isRemote(&place)) {
        const reply = ask("PUT", `${place}/api/v1/packages/${package.name}/${package.version!}`, &token(&place, &package.name)?, &archive)?;
        if (reply.status != 201) { return Err(`cannot publish ${title}: ${reply.problem()}`); }
        // Some versions wait for a decision first.
        const message = textAt(&reply.content()?, "message");
        if (!message.isEmpty()) { return Ok(`sent ${title} to ${place}, but it is not public yet: ${message}`); }
        return Ok(`published ${title} to ${place}`);
    }
    const parent = `${place}/${package.name}`;
    const target = `${parent}/${package.version!}`;
    if (exists(&target)) { return Err(`${title} is already published`); }
    const work = `${parent}/.tmp-${id()}`;
    const written = unpack(&archive, &work);
    if (written.isErr() || rename(&work, &target).isErr()) {
        const _ = removeTree(&work);
        written?;
        return Err(`cannot create '${target}'`);
    }
    return Ok(`published ${target}`);
}

// Take a version back, so that no new package chooses it, or undo this.
export function yank(name: str, version: str, undo: bool): Step<String> {
    const place = address();
    if (!isRemote(&place)) { return Err(String.from("only registries on a server can take versions back")); }
    if (!isPackageName(name) || Version.parse(version) == null) { return Err(`'${name}@${version}' is not a package with a version`); }
    const action = undo ? "restore" : "yank";
    const reply = ask("POST", `${place}/api/v1/packages/${name}/${version}/${action}`, &token(&place, name)?, [])?;
    if (reply.status != 200) { return Err(`cannot change '${name}' ${version}: ${reply.problem()}`); }
    return Ok(`${undo ? "restored" : "yanked"} '${name}' ${version}`);
}

export function search(words: str): Step<String> {
    const place = address();
    let out = String.new();
    if (!isRemote(&place)) {
        let names = readDirectory(&place).mapErr((error) => `cannot read '${place}': ${error}`)?;
        names.sort();
        for (const name of &names) { if (name.contains(words) && isPackageName(name)) { out.push(`${name}\n`); } }
        return Ok(out);
    }
    const reply = ask("GET", `${place}/api/v1/search?q=${encodeComponent(words)}`, "", [])?;
    if (reply.status != 200) { return Err(`the registry answers: ${reply.problem()}`); }
    for (const item of (reply.json()?.get("packages") ?? &Json.array()).asArray()) {
        out.push(`${`${textAt(item, "name")} ${textAt(item, "version")}`.padEnd(28)} ${textAt(item, "description")}\n`);
    }
    return Ok(out);
}
