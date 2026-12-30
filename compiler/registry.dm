// Registries that packages are published to and downloaded from. A registry
// is a directory or the URL of a server, see
// https://github.com/doomlang/registry-server.
import { show } from "./terminal.dm";
import { ARCHIVE_LIMIT, pack, unpack } from "./archive.dm";
import { cacheDirectory, describe, Graph, isPackageName } from "./package.dm";
import { VERSION } from "./options.dm";
import {
    createDirectories, exists, isDirectory, readDirectory, readText, removeTree, rename, setMode, writeAtomic, writeText,
} from "std/fs";
import { Sha256 } from "std/hash";
import { encode } from "std/hex";
import { Client, Request } from "std/http";
import { Json } from "std/json";
import { directory } from "std/path";
import { Command, environment, id } from "std/process";
import { Requirement, Version } from "std/semver";
import { Duration } from "std/time";
import { encodeComponent, Uri } from "std/uri";

type Step<T> = Result<T, String>;

const PUBLIC: str = "https://api.doompkg.org";

// Where people create accounts and tokens for the public registry.
const WEBSITE: str = "https://doompkg.org";

// Where packages come from: DOOM_REGISTRY, the server of the last login, or
// the public registry.
export function address(): String {
    const given = environment("DOOM_REGISTRY") ?? textAt(&credentials(), "default");
    return given.isEmpty() ? String.from(PUBLIC) : (given.stripSuffix("/") ?? given.asStr()).toString();
}

// Where a token for a registry comes from, for people who need one.
export function tokenPage(place: str): String | null {
    return place == PUBLIC ? Some(`${WEBSITE}/settings/tokens`) : null;
}

function isRemote(place: str): bool {
    return place.startsWith("http://") || place.startsWith("https://");
}

struct Release {
    version: Version;
    yanked: bool;
    checksum: String;
}

function textAt(value: &Json, key: str): String {
    return ((value.get(key) ?? &Json.Null).asText() ?? "").toString();
}

function releases(place: str, name: str): Step<Vector<Release>> {
    let out = Vector<Release>.new();
    if (!isRemote(place)) {
        const names = readDirectory(`${place}/${name}`).mapErr((_) => `the registry has no package '${name}'`)?;
        for (const entry of &names) {
            const version = Version.parse(entry);
            if (version != null) { out.push(Release { version: version!, yanked: false, checksum: String.new() }); }
        }
        return Ok(out);
    }
    const reply = ask("GET", `${place}/api/v1/packages/${name}/versions`, "", [])?;
    if (reply.status == 404) { return Err(`the registry has no package '${name}'`); }
    const about = reply.json()?;
    for (const item of (about.get("versions") ?? &Json.array()).asArray()) {
        const version = Version.parse(&textAt(item, "version"));
        if (version == null) { continue; }
        const yanked = (item.get("yanked") ?? &Json.Null).asBool() ?? false;
        out.push(Release { version: version!, yanked: yanked, checksum: textAt(item, "checksum") });
    }
    return Ok(out);
}

// The highest version that satisfies a requirement.
export function pickVersion(name: str, wanted: &Requirement): Step<Version> {
    let best: Version | null = null;
    for (const item of releases(&address(), name)?.intoIterator()) {
        if (item.yanked || !wanted.accepts(&item.version)) { continue; }
        if (best == null || best! < item.version) { best = item.version; }
    }
    return best.okOr(`no version of '${name}' satisfies '${wanted}'`);
}

// The directory with the files of a published version. Downloads stay in the
// cache.
export function obtain(name: str, version: &Version): Step<String> {
    const place = address();
    if (!isRemote(&place)) { return Ok(`${place}/${name}/${version}`); }
    const cache = `${cacheDirectory()?}/registry/${encode(Sha256.digest(place.bytes())[..8])}`;
    const target = `${cache}/${name}/${version}`;
    if (isDirectory(&target)) { return Ok(target); }
    const known = releases(&place, name)?.intoIterator().filter((item) => item.version == *version).next();
    if (known == null) { return Err(`the registry has no version ${version} of '${name}'`); }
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

// Put a package into the registry. A published version never changes.
export function publish(graph: &Graph, checkOnly: bool): Step<String> {
    const package = &graph.packages[0];
    if (package.version == null) { return Err(String.from("a published package needs a 'version'")); }
    for (const other of &graph.packages[1..]) {
        match (other.source) {
            Local => { return Err(`'${other.name}' is a local dependency, publish it first`); },
            _ => {},
        }
    }
    const about = describe(&package.root)?;
    const archive = pack(&package.root)?;
    const title = `'${package.name}' ${package.version!}`;
    if (checkOnly) {
        if (textAt(&about, "description").isEmpty()) { return Ok(`${title} is ready, a 'description' in doom.toml would help others`); }
        return Ok(`${title} is ready, ${archive.length} bytes`);
    }
    const place = address();
    if (isRemote(&place)) {
        const reply = ask("PUT", `${place}/api/v1/packages/${package.name}/${package.version!}`, &token(&place)?, &archive)?;
        if (reply.status != 201) { return Err(`cannot publish ${title}: ${reply.problem()}`); }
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
    const reply = ask("POST", `${place}/api/v1/packages/${name}/${version}/${action}`, &token(&place)?, [])?;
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

// Tokens

function credentialsFile(): String | null {
    const own = environment("DOOM_CREDENTIALS");
    if (own != null) { return own; }
    return (environment("HOME") ?? environment("APPDATA")).map((home) => `${home}/.config/doom/credentials.json`);
}

function credentials(): Json {
    const file = credentialsFile();
    if (file == null) { return Json.object(); }
    return Json.parse(&(readText(&file!).ok() ?? String.new())).ok() ?? Json.object();
}

// Remember the token of a registry for later commands.
export function login(url: str, secret: str): Step<String> {
    const place = (url.stripSuffix("/") ?? url).toString();
    if (!isRemote(&place)) { return Err(`'${url}' is not the URL of a registry`); }
    if (secret.isEmpty() || !secret.bytes().every((byte) => *byte > 32 && *byte < 127)) { return Err(String.from("the token is not valid")); }
    const reply = ask("GET", `${place}/api/v1/user`, secret, [])?;
    if (reply.status != 200) { return Err(`the registry answers: ${reply.problem()}`); }
    const file = credentialsFile().okOr(String.from("set DOOM_CREDENTIALS to a file for tokens"))?;
    let known = credentials();
    let tokens = (known.get("tokens") ?? &Json.object()).clone();
    tokens.set(&place, Json.from(secret));
    known.set("tokens", tokens);
    known.set("default", Json.from(&place));
    createDirectories(directory(&file)).mapErr((error) => `cannot create '${file}': ${error}`)?;
    // Nobody else may read the file, not even before it is complete.
    if (!exists(&file)) { writeText(&file, "{}").mapErr((error) => `cannot write '${file}': ${error}`)?; }
    const _ = setMode(&file, 0o600);
    writeText(&file, `${known}`).mapErr((error) => `cannot write '${file}': ${error}`)?;
    return Ok(`logged in to ${place} as ${textAt(&reply.json()?, "name")}`);
}

function token(place: str): Step<String> {
    const own = environment("DOOM_TOKEN");
    if (own != null) { return Ok(own!); }
    const known = credentials();
    const found = (known.get("tokens") ?? &Json.Null).get(place).map((item) => item.asText() ?? "") ?? "";
    if (found.isEmpty()) {
        return Err(place == PUBLIC ? `use 'doom login' first, with a token from ${tokenPage(place)!}, or set DOOM_TOKEN` : `use 'doom login ${place}' first, or set DOOM_TOKEN`);
    }
    return Ok(found.toString());
}

// Requests

struct Reply {
    status: u16;
    body: Vector<u8>;

    function json(self: &Reply): Step<Json> {
        if (self.status != 200) { return Err(`the registry answers: ${self.problem()}`); }
        const text = String.fromUtf8(&self.body) ?? String.new();
        return Json.parse(&text).mapErr((_) => String.from("the registry sent an invalid answer"));
    }

    // The explanation of the server.
    function problem(self: &Reply): String {
        const text = String.fromUtf8(&self.body) ?? String.new();
        const message = textAt(&(Json.parse(&text).ok() ?? Json.object()), "error");
        return message.isEmpty() ? `status ${self.status}` : message;
    }
}

function isLocal(url: str): bool {
    const uri = Uri.parse(url);
    if (uri == null) { return false; }
    const host = uri!.host ?? "";
    return host == "localhost" || host == "127.0.0.1" || host == "[::1]";
}

function ask(method: str, url: str, secret: str, body: []u8): Step<Reply> {
    if (!secret.isEmpty() && !url.startsWith("https://") && !isLocal(url)) { return Err(String.from("a token is only sent over https")); }
    let request = Request.new(method, requestTarget(url));
    if (!secret.isEmpty()) { request.headers.set("Authorization", `Bearer ${secret}`); }
    if (!body.isEmpty()) { request.headers.set("Content-Type", "application/gzip"); }
    request.body.append(body);
    let client = Client.new();
    client.headers.set("User-Agent", `doom/${VERSION}`);
    client.bodyLimit = ARCHIVE_LIMIT * 2;
    return match (client.send(url, request)) {
        Ok(response) => Ok(Reply { status: response.status, body: response.body }),
        Err(Unsupported) => askCurl(method, url, secret, body),
        Err(error) => Err(`cannot reach the registry: ${error}`),
    };
}

function requestTarget(url: str): str {
    const start = (url.indexOf("://") ?? 0) + 3;
    const slash = url[start..].indexOf("/");
    return slash == null ? "/" : url[start + slash!..];
}

// For systems without std/tls. curl brings its own encryption. Its options
// come from standard input, where other users cannot see the token.
function askCurl(method: str, url: str, secret: str, body: []u8): Step<Reply> {
    const file = `${cacheDirectory()?}/upload-${id()}`;
    let settings = `url = "${url}"\nrequest = "${method}"\nuser-agent = "doom/${VERSION}"\nmax-filesize = ${ARCHIVE_LIMIT * 2}\n`;
    if (!secret.isEmpty()) { settings.push(`header = "Authorization: Bearer ${secret}"\n`); }
    if (!body.isEmpty()) {
        createDirectories(directory(&file)).mapErr((error) => `cannot create '${file}': ${error}`)?;
        writeAtomic(&file, body).mapErr((error) => `cannot write '${file}': ${error}`)?;
        settings.push(`data-binary = "@${file.replace("\\", "/")}"\nheader = "Content-Type: application/gzip"\n`);
    }
    let command = Command.new("curl");
    for (const item of ["--silent", "--show-error", "--proto", "=https", "--config", "-", "--write-out", "\n%{http_code}"]) { command.arg(*item); }
    const result = command.capture(settings.bytes(), Duration.fromSeconds(300));
    const _ = removeTree(&file);
    const done = result.mapErr((error) => `registries with https need curl on this system: ${error}`)?;
    if (done.status != 0) { return Err(`cannot reach the registry: ${String.fromUtf8Lossy(&done.stderr).trim()}`); }
    const line = done.stdout.length - done.stdout.iterate().reduce(0 as usize, (count, byte) => *byte == '\n' ? 0 : count + 1);
    const status = (String.fromUtf8(done.stdout[line..]) ?? String.new()).parseU64() ?? 0;
    return Ok(Reply { status: status as u16, body: Vector.from(done.stdout[..line - 1]) });
}
