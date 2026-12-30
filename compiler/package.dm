// Packages: `doom.toml` manifests, dependency resolution, and `doom.lock`.
import { encode } from "std/hex";
import { Sha256 } from "std/hash";
import { Json, writeJsonText } from "std/json";
import { Requirement, Version } from "std/semver";
import { environment, id, Command } from "std/process";
import {
    canonicalPath, copyFile, createDirectories, exists, isDirectory, linkMetadata, readBytes, readDirectory, readText,
    removeTree, rename, writeAtomic,
} from "std/fs";
import * as path from "std/path";
import * as toml from "std/toml";

type Step<T> = Result<T, String>;

export enum Source {
    // The package being built, or one in a directory that can change.
    Local,
    // An immutable snapshot with the checksum of its files.
    Git(url: String, commit: String),
    Registry,

    function clone(self: &Source): Source {
        return match (self) {
            Local => Source.Local,
            Git(url, commit) => Source.Git(url.clone(), commit.clone()),
            Registry => Source.Registry,
        };
    }
}

export struct Alias {
    name: String;
    // Index in the graph.
    package: u32;
}

export struct Package {
    name: String;
    version: Version | null;
    // Absolute directory of the manifest.
    root: String;
    // Program and library entry files, relative to the root.
    main: String;
    library: String;
    source: Source;
    aliases: Vector<Alias>;
    // Inputs for the C compiler.
    native: Vector<String>;
    links: Vector<String>;
    flags: Vector<String>;
}

extend Package {
    function clone(self: &Package): Package {
        let aliases = Vector<Alias>.new();
        for (const item of &self.aliases) { aliases.push(Alias { name: item.name.clone(), package: item.package }); }
        return Package {
            name: self.name.clone(),
            version: self.version == null ? null : Some(self.version!.clone()),
            root: self.root.clone(),
            main: self.main.clone(),
            library: self.library.clone(),
            source: self.source.clone(),
            aliases: aliases,
            native: copyList(&self.native),
            links: copyList(&self.links),
            flags: copyList(&self.flags),
        };
    }
}

function copyList(items: []String): Vector<String> {
    let out = Vector<String>.new();
    for (const item of items) { out.push(item.clone()); }
    return out;
}

export struct Graph {
    // The package being built comes first.
    packages: Vector<Package>;

    function clone(self: &Graph): Graph {
        let copies = Vector<Package>.new();
        for (const item of &self.packages) { copies.push(item.clone()); }
        return Graph { packages: copies };
    }

    function new(): Graph {
        return Graph { packages: Vector.new() };
    }

    // Find the file and package of "shapes" or "shapes/circle", imported by
    // another package.
    function locate(self: &Graph, from: u32, name: str): (String, u32) | null {
        if (from as usize >= self.packages.length) { return null; }
        const slash = name.indexOf("/");
        const alias = slash == null ? name : name[..slash!];
        for (const item of &self.packages[from].aliases) {
            if (item.name != alias) { continue; }
            const target = &self.packages[item.package];
            if (slash == null) { return (`${target.root}/${target.library}`, item.package); }
            return (`${target.root}/${path.directory(&target.library)}/${name[slash! + 1..]}.dm`, item.package);
        }
        return null;
    }
}

// The closest directory with a manifest, starting from a file or directory.
export function findRoot(start: str): String | null {
    let at = match (canonicalPath(start)) {
        Ok(found) => found,
        Err(_) => { return null; },
    };
    while (true) {
        if (exists(`${at}/doom.toml`)) { return at; }
        const parent = path.directory(&at).toString();
        if (parent == at || parent.length == 0 || parent == ".") { return null; }
        at = parent;
    }
    return null;
}

export function isPackageName(name: str): bool {
    if (name.length == 0 || name.length > 64 || !(name[0] >= 'a' && name[0] <= 'z')) { return false; }
    for (const byte of name.bytes()) {
        const letter = *byte >= 'a' && *byte <= 'z' || *byte >= '0' && *byte <= '9';
        if (!letter && *byte != '-' && *byte != '_') { return false; }
    }
    return true;
}

function field(table: &Json, key: str, where: str): Step<String | null> {
    const value = table.get(key);
    if (value == null) { return Ok(null); }
    const text = value!.asText();
    if (text == null) { return Err(`'${key}' in ${where} must be a string`); }
    return Ok(text!.toString());
}

function list(table: &Json, key: str, where: str): Step<Vector<String>> {
    let out = Vector<String>.new();
    const value = table.get(key);
    if (value == null) { return Ok(out); }
    for (const item of value!.asArray()) {
        const text = item.asText();
        if (text == null) { return Err(`'${key}' in ${where} must be a list of strings`); }
        out.push(text!.toString());
    }
    return Ok(out);
}

// Paths in a manifest stay inside the package.
function inside(name: str, where: str): Step<void> {
    const clean = path.normalize(name);
    if (path.isAbsolute(name) || clean == ".." || clean.startsWith("../")) {
        return Err(`'${name}' in ${where} leaves the package`);
    }
    return Ok();
}

struct Manifest {
    package: Package;
    dependencies: Vector<(String, Json)>;
}

function readManifest(root: str, source: Source): Step<Manifest> {
    const file = `${root}/doom.toml`;
    const text = readText(&file).mapErr((error) => `cannot read '${file}': ${error}`)?;
    const document = toml.parse(&text).mapErr((error) => `${file}: ${error}`)?;
    const missing = Json.object();
    const about = document.get("package") ?? &missing;
    const name = field(about, "name", &file)?;
    if (name == null || !isPackageName(&name!)) {
        return Err(`${file}: [package] needs a 'name' of lowercase letters, digits, '-', and '_'`);
    }
    const number = field(about, "version", &file)?;
    let version: Version | null = null;
    if (number != null) {
        version = Version.parse(&number!);
        if (version == null) { return Err(`${file}: '${number!}' is not a semantic version`); }
    }
    const settings = document.get("build") ?? &missing;
    const package = Package {
        name: name!,
        version: version,
        root: String.from(root),
        main: field(about, "main", &file)? ?? String.from("src/main.dm"),
        library: field(about, "library", &file)? ?? String.from("src/lib.dm"),
        source: source,
        aliases: Vector.new(),
        native: list(settings, "native", &file)?,
        links: list(settings, "link", &file)?,
        flags: list(settings, "cflags", &file)?,
    };
    inside(&package.main, &file)?;
    inside(&package.library, &file)?;
    for (const item of &package.native) { inside(item, &file)?; }
    let dependencies = Vector<(String, Json)>.new();
    const wanted = document.get("dependencies");
    if (wanted != null) {
        match (wanted!) {
            Object(fields) => {
                for (const (key, value) of fields) {
                    if (!isPackageName(key)) { return Err(`${file}: '${key}' is not a valid package name`); }
                    dependencies.push((key.clone(), value.clone()));
                }
            },
            _ => { return Err(`${file}: [dependencies] must be a table`); },
        }
    }
    return Ok(Manifest { package: package, dependencies: dependencies });
}

// One package pinned by the lock file.
struct Locked {
    name: String;
    version: String;
    source: String;
    checksum: String;
}

function readLock(file: str): Step<Vector<Locked>> {
    let out = Vector<Locked>.new();
    if (!exists(file)) { return Ok(out); }
    const text = readText(file).mapErr((error) => `cannot read '${file}': ${error}`)?;
    const document = toml.parse(&text).mapErr((error) => `${file}: ${error}`)?;
    if ((document.get("version") ?? &Json.Null).asInt() != 1) { return Err(`${file}: unsupported lock file version`); }
    for (const item of (document.get("package") ?? &Json.array()).asArray()) {
        out.push(Locked {
            name: field(item, "name", file)? ?? String.new(),
            version: field(item, "version", file)? ?? String.new(),
            source: field(item, "source", file)? ?? String.new(),
            checksum: field(item, "checksum", file)? ?? String.new(),
        });
    }
    return Ok(out);
}

// Files that belong to a package, relative to its root and sorted.
function packageFiles(root: str, below: str, out: &mut Vector<String>): Step<void> {
    const directory = below.length == 0 ? String.from(root) : `${root}/${below}`;
    let names = readDirectory(&directory).mapErr((error) => `cannot read '${directory}': ${error}`)?;
    names.sort();
    for (const name of &names) {
        if (name.startsWith(".") || below.length == 0 && (name == "target" || name == "doom.lock")) { continue; }
        const child = below.length == 0 ? name.clone() : `${below}/${name}`;
        const full = `${root}/${child}`;
        const info = linkMetadata(&full).mapErr((error) => `cannot read '${full}': ${error}`)?;
        match (info.kind) {
            Directory => { packageFiles(root, &child, out)?; },
            File => { out.push(child); },
            _ => { return Err(`'${full}' is neither a file nor a directory`); },
        }
    }
    return Ok();
}

// Digest of the names and contents of all files.
export function checksum(root: str): Step<String> {
    let files = Vector<String>.new();
    packageFiles(root, "", &mut files)?;
    let state = Sha256.new();
    for (const name of &files) {
        const bytes = readBytes(`${root}/${name}`).mapErr((error) => `cannot read '${root}/${name}': ${error}`)?;
        state.update(`${name}\0${bytes.length}\0`.bytes());
        state.update(&bytes);
    }
    const digest = state.finish();
    return Ok(encode(&digest));
}

// Where downloaded packages are kept.
function cacheDirectory(): Step<String> {
    const own = environment("DOOM_CACHE");
    if (own != null) { return Ok(own!); }
    const home = environment("HOME") ?? environment("LOCALAPPDATA");
    if (home == null) { return Err(String.from("set DOOM_CACHE to a directory for downloaded packages")); }
    return Ok(`${home!}/.cache/doom`);
}

function git(arguments: []str, directory: str): Step<String> {
    let command = Command.new("git");
    for (const argument of arguments) { command.arg(*argument); }
    if (directory.length > 0) { command.workingDirectory(directory); }
    const result = command.output().mapErr((error) => `cannot run git: ${error}`)?;
    if (result.status != 0) { return Err(`git ${arguments[0]} failed`); }
    return Ok((String.fromUtf8(&result.stdout) ?? String.new()).trim().toString());
}

function isCommit(text: str): bool {
    if (text.length != 40) { return false; }
    for (const byte of text.bytes()) {
        if (!(*byte >= '0' && *byte <= '9' || *byte >= 'a' && *byte <= 'f')) { return false; }
    }
    return true;
}

// Find the commit a branch or tag points to.
function findCommit(url: str, reference: str): Step<String> {
    if (isCommit(reference)) { return Ok(reference.toString()); }
    const listing = git(["ls-remote", "--", url, reference, `${reference}^{}`], "")?;
    let commit = String.new();
    for (const line of listing.lines()) {
        const space = line.indexOf("\t") ?? 0;
        // An annotated tag is followed by the commit it names.
        if (commit.length == 0 || line.endsWith("^{}")) { commit = line[..space].toString(); }
    }
    if (!isCommit(&commit)) { return Err(`'${url}' has no branch or tag '${reference}'`); }
    return Ok(commit);
}

// Download one commit into the cache and return its directory.
function fetchCommit(url: str, commit: str): Step<String> {
    const cache = cacheDirectory()?;
    const digest = Sha256.digest(url.bytes());
    const target = `${cache}/git/${encode(digest[0..8])}-${commit}`;
    if (isDirectory(&target)) { return Ok(target); }
    const work = `${cache}/git/tmp-${id()}`;
    createDirectories(&work).mapErr((error) => `cannot create '${work}': ${error}`)?;
    let result = git(["init", "--quiet"], &work);
    if (result.isOk()) { result = git(["fetch", "--quiet", "--depth", "1", "--", url, commit], &work); }
    if (result.isOk()) { result = git(["-c", "advice.detachedHead=false", "checkout", "--quiet", commit], &work); }
    if (result.isErr() || rename(&work, &target).isErr()) {
        const _ = removeTree(&work);
        if (isDirectory(&target)) { return Ok(target); }
        result?;
        return Err(`cannot create '${target}'`);
    }
    return Ok(target);
}

// The highest version in the registry that satisfies every requirement.
function pickVersion(name: str, wanted: &Requirement): Step<Version> {
    const directory = `${registry()?}/${name}`;
    const names = readDirectory(&directory).mapErr((_) => `the registry has no package '${name}'`)?;
    let best: Version | null = null;
    for (const entry of &names) {
        const version = Version.parse(entry);
        if (version == null || !wanted.accepts(&version!)) { continue; }
        if (best == null || best! < version!) { best = version; }
    }
    if (best == null) { return Err(`no version of '${name}' satisfies '${wanted}'`); }
    return Ok(best!);
}

function registry(): Step<String> {
    const found = environment("DOOM_REGISTRY");
    if (found == null) { return Err(String.from("set DOOM_REGISTRY to the directory of a package registry")); }
    return Ok(found!);
}

struct Resolver {
    graph: Graph;
    old: Vector<Locked>;
    locked: Vector<Locked>;
    // Packages whose dependencies are being resolved.
    active: Vector<u32>;

    // The pinned entry of a package from the same source.
    function pinned(self: &Resolver, name: str, source: str): (&Locked) | null {
        for (const item of &self.old) {
            if (item.name == name && item.source.startsWith(source)) { return item; }
        }
        return null;
    }

    function add(self: &mut Resolver, root: str, source: Source): Step<u32> {
        const directory = canonicalPath(root).mapErr((error) => `cannot open package '${root}': ${error}`)?;
        for (const i of 0..self.graph.packages.length) {
            if (self.graph.packages[i].root != directory) { continue; }
            if (self.active.contains(&(i as u32))) {
                return Err(`package '${self.graph.packages[i].name}' depends on itself`);
            }
            return Ok(i as u32);
        }
        const index = self.graph.packages.length as u32;
        const manifest = readManifest(&directory, source)?;
        const (package, dependencies) = (manifest.package, manifest.dependencies);
        self.graph.packages.push(package);
        self.active.push(index);
        for (const item of &dependencies) {
            const target = self.dependency(&directory, &item.0, &item.1)?;
            self.graph.packages[index].aliases.push(Alias { name: item.0.clone(), package: target });
        }
        self.active.pop();
        return Ok(index);
    }

    private function dependency(self: &mut Resolver, from: str, alias: str, given: &Json): Step<u32> {
        const where = `dependency '${alias}'`;
        const short = given.asText();
        let table = Json.object();
        if (short != null) { table.set("version", Json.from(short!)); }
        const entry = short != null ? &table : given;
        const name = field(entry, "package", &where)? ?? String.from(alias);
        const requirement = field(entry, "version", &where)?;
        const wanted = Requirement.parse(requirement == null ? "*" : requirement!.asStr());
        if (wanted == null) { return Err(`${where} has an invalid version requirement`); }
        const place = field(entry, "path", &where)?;
        const url = field(entry, "git", &where)?;
        let index: u32 = 0;
        if (place != null) {
            index = self.add(path.join(from, &place!), Source.Local)?;
        } else if (url != null) {
            const reference = field(entry, "commit", &where)? ?? field(entry, "tag", &where)?
                ?? field(entry, "branch", &where)? ?? String.from("HEAD");
            if (url!.startsWith("-") || reference.startsWith("-")) { return Err(`${where} has an invalid source`); }
            const source = `git+${url!}?${reference}#`;
            const known = self.pinned(&name, &source);
            const commit = known == null ? findCommit(&url!, &reference)? : known!.source[source.length..].toString();
            if (!isCommit(&commit)) { return Err(`${where} has an invalid commit in the lock file`); }
            const directory = fetchCommit(&url!, &commit)?;
            index = self.add(&directory, Source.Git(url!.clone(), commit.clone()))?;
            self.lock(index, `${source}${commit}`)?;
        } else if (requirement != null) {
            if (!isPackageName(&name)) { return Err(`${where} has an invalid package name`); }
            const known = self.pinned(&name, "registry");
            let version: Version | null = null;
            if (known != null) { version = Version.parse(&known!.version); }
            if (version == null || !wanted!.accepts(&version!)) { version = pickVersion(&name, &wanted!)?; }
            index = self.add(`${registry()?}/${name}/${version!}`, Source.Registry)?;
            self.lock(index, String.from("registry"))?;
        } else {
            return Err(`${where} needs a 'path', 'git', or 'version'`);
        }
        const found = &self.graph.packages[index];
        if (found.name != name) { return Err(`${where} contains package '${found.name}' instead of '${name}'`); }
        if (requirement != null && (found.version == null || !wanted!.accepts(&found.version!))) {
            return Err(`${where} does not satisfy version '${requirement!}'`);
        }
        return Ok(index);
    }

    // Record an immutable package and compare it with the lock file.
    private function lock(self: &mut Resolver, index: u32, source: String): Step<void> {
        const package = &self.graph.packages[index];
        const version = package.version == null ? String.new() : `${package.version!}`;
        for (const item of &self.locked) {
            if (item.name == package.name && item.version == version && item.source == source) { return Ok(); }
        }
        const digest = checksum(&package.root)?;
        for (const item of &self.old) {
            const same = item.name == package.name && item.version == version && item.source == source;
            if (same && item.checksum != digest) {
                return Err(`package '${package.name}' ${version} differs from doom.lock, its files were changed`);
            }
        }
        self.locked.push(Locked { name: package.name.clone(), version: version, source: source, checksum: digest });
        return Ok();
    }
}

function lockText(items: []Locked): String {
    let out = String.from("# Written by doom. Commit this file to pin dependencies.\nversion = 1\n");
    for (const item of items) {
        out.push("\n[[package]]\n");
        for (const pair of [
            ("name", item.name.asStr()), ("version", item.version.asStr()),
            ("source", item.source.asStr()), ("checksum", item.checksum.asStr()),
        ]) {
            if (pair.1.length == 0) { continue; }
            out.push(`${pair.0} = `);
            writeJsonText(pair.1, &mut out);
            out.push("\n");
        }
    }
    return out;
}

// Load a package with its dependencies. The lock file decides which versions
// are used, unless `update` asks for newer ones. With `frozen` it may not change.
export function resolve(root: str, update: bool, frozen: bool): Step<Graph> {
    const file = `${root}/doom.lock`;
    let resolver = Resolver {
        graph: Graph.new(),
        old: update ? Vector.new() : readLock(&file)?,
        locked: Vector.new(),
        active: Vector.new(),
    };
    resolver.add(root, Source.Local)?;
    resolver.locked.sortBy((a, b) => a.name.compare(&b.name));
    const text = lockText(&resolver.locked);
    const present = readText(&file).ok();
    const same = present == null ? resolver.locked.length == 0 : present! == text;
    if (!same) {
        if (frozen) { return Err(String.from("doom.lock is out of date")); }
        writeAtomic(&file, text.bytes()).mapErr((error) => `cannot write '${file}': ${error}`)?;
    }
    return Ok(resolver.graph);
}

const MAIN_TEMPLATE = "function main(): void {\n    println(\"Hello from DOOM!\");\n}\n";
const LIBRARY_TEMPLATE = "export function add(left: i32, right: i32): i32 {\n    return left + right;\n}\n\ntest \"add\" {\n    assert(add(1, 2) == 3, \"wrong sum\");\n}\n";

// Create a new package. Existing files are never replaced.
export function create(directory: str, name: str, library: bool): Step<void> {
    if (!isPackageName(name)) {
        return Err(`'${name}' is not a valid package name, use lowercase letters, digits, '-', and '_'`);
    }
    if (exists(`${directory}/doom.toml`)) { return Err(`'${directory}/doom.toml' already exists`); }
    const source = `${directory}/src`;
    createDirectories(&source).mapErr((error) => `cannot create '${source}': ${error}`)?;
    const entry = library ? "src/lib.dm" : "src/main.dm";
    const text = library ? LIBRARY_TEMPLATE : MAIN_TEMPLATE;
    const manifest = `[package]\nname = "${name}"\nversion = "0.1.0"\n\n[dependencies]\n`;
    for (const item of [("doom.toml", manifest.asStr()), (entry, text), (".gitignore", "target/\n")]) {
        const file = `${directory}/${item.0}`;
        if (exists(&file)) { continue; }
        writeAtomic(&file, item.1.bytes()).mapErr((error) => `cannot write '${file}': ${error}`)?;
    }
    return Ok();
}

// Replace the entry of a dependency in a manifest, or remove it when `entry`
// is empty. Other lines, including comments, stay as they are.
export function editDependency(root: str, name: str, entry: str): Step<void> {
    const file = `${root}/doom.toml`;
    const text = readText(&file).mapErr((error) => `cannot read '${file}': ${error}`)?;
    let lines = Vector<str>.new();
    let within = false;
    let place: usize | null = null;
    let found = false;
    for (const line of text.lines()) {
        const clean = line.trim();
        if (clean.startsWith("[")) { within = clean == "[dependencies]"; }
        if (within) {
            const equals = line.indexOf("=");
            if (equals != null && line[..equals!].trim() == name) {
                found = true;
                continue;
            }
            if (clean.length > 0) { place = lines.length + 1; }
        }
        lines.push(line);
    }
    if (entry.length == 0 && !found) { return Err(`'${name}' is not a dependency`); }
    if (entry.length > 0) {
        if (place == null) {
            lines.push("");
            lines.push("[dependencies]");
            place = lines.length;
        }
        lines.insert(place!, entry);
    }
    const next = `${lines.join("\n")}\n`;
    writeAtomic(&file, next.bytes()).mapErr((error) => `cannot write '${file}': ${error}`)?;
    // Keep the old manifest when the new one does not work.
    const resolved = resolve(root, false, false);
    if (resolved.isErr()) { const _ = writeAtomic(&file, text.bytes()); }
    resolved?;
    return Ok();
}

// Copy a package into the registry. A published version never changes.
export function publish(graph: &Graph): Step<String> {
    const package = &graph.packages[0];
    if (package.version == null) { return Err(String.from("a published package needs a 'version'")); }
    for (const other of &graph.packages[1..]) {
        match (other.source) {
            Local => { return Err(`'${other.name}' is a local dependency, publish it first`); },
            _ => {},
        }
    }
    const parent = `${registry()?}/${package.name}`;
    const target = `${parent}/${package.version!}`;
    if (exists(&target)) { return Err(`'${package.name}' ${package.version!} is already published`); }
    const work = `${parent}/.tmp-${id()}`;
    let files = Vector<String>.new();
    packageFiles(&package.root, "", &mut files)?;
    for (const name of &files) {
        const to = `${work}/${name}`;
        createDirectories(path.directory(&to)).mapErr((error) => `cannot create '${to}': ${error}`)?;
        copyFile(`${package.root}/${name}`, &to).mapErr((error) => `cannot copy '${name}': ${error}`)?;
    }
    const moved = rename(&work, &target);
    if (moved.isErr()) {
        const _ = removeTree(&work);
        return Err(`cannot create '${target}'`);
    }
    return Ok(target);
}
