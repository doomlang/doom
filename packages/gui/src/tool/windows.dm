// The setup for Windows, which is a small DOOM program with the files inside, and an
// archive for those who want no setup.
import { embedText } from "std/embed";
import { removeTree } from "std/fs";
import { Json } from "std/json";
import { Version } from "std/semver";
import { Entry, EntryKind } from "std/tar";
import { packZip } from "std/zip";
import { Build, compile, load, OUTPUT, resourceEntries, save } from "./bundle.dm";
import { About, data, resources } from "./icon.dm";
import { doom, must, shell, Step } from "./project.dm";

export function bundleWindows(build: &mut Build): Step<void> {
    const (name, manifest) = (build.name().toString(), build.project.manifest.clone());
    const work = `${OUTPUT}/setup`;
    const version = Version.parse(&manifest.version) ?? return Err(`'${manifest.version}' is not a version`);
    const about = (file: str, title: str): Vector<u8> => resources(&build.icon, &About {
        name: title.toString(), version: version.clone(), publisher: manifest.gui.publisher.clone(), copyright: manifest.gui.copyright.clone(),
        file: file.toString(),
    });
    const (own, setup, removal) = (about(&`${name}.exe`, &manifest.gui.name), about("setup.exe", &`${manifest.gui.name} Setup`), about("uninstall.exe", &`Remove ${manifest.gui.name}`));

    const program = `${OUTPUT}/${name}.exe`;
    save(&`${work}/program.res`, &own)?;
    compile(build, &program, &["--link", &`${work}/program.res`])?;
    sign(build, &program)?;

    let files = Vector.of([entryOf(&`${name}.exe`, load(&program)?)]);
    files.append(&resourceEntries(build, "")?);
    const portable = build.fileFor("-portable.zip");
    save(&portable, &pack(&files)?)?;

    // The program that removes everything is the setup without files.
    let size: usize = 0;
    for (const entry of &files) { size += entry.bytes.length; }
    save(&`${work}/doom.toml`, "[package]\nname = \"setup\"\n\n[build]\nnative = [\"c/setup.c\"]\nconsole = false\n\n[build.windows]\nlink = [\"-luser32\", \"-lgdi32\", \"-lcomctl32\", \"-ladvapi32\", \"-lshell32\", \"-lole32\", \"-luuid\", \"-lurlmon\"]\n".bytes())?;
    save(&`${work}/src/main.dm`, embedText("setup/main.dm").bytes())?;
    save(&`${work}/c/setup.c`, embedText("setup/setup.c").bytes())?;
    save(&`${work}/settings.json`, settingsOf(build, (size / 1024) as u32).bytes())?;
    save(&`${work}/uninstall.res`, &removal)?;
    const uninstall = `${work}/uninstall.exe`;
    compileSetup(&work, "uninstall")?;
    sign(build, &uninstall)?;
    files.push(entryOf("uninstall.exe", load(&uninstall)?));

    let whole = setup;
    whole.append(&data(1, &pack(&files)?));
    save(&`${work}/setup.res`, &whole)?;
    compileSetup(&work, "setup")?;
    const path = build.fileFor("-setup.exe");
    save(&path, &load(&`${work}/setup.exe`)?)?;
    sign(build, &path)?;
    build.add(&path, Some(&`windows-${build.processor}`));
    build.add(&portable, null);
    const _ = removeTree(&work);
    return Ok();
}

function compileSetup(work: str, name: str): Step<void> {
    let command = doom();
    for (const word of ["build", "--release", "-o", &`${name}.exe`, "--link", &`${name}.res`]) { command.arg(*word); }
    command.workingDirectory(work);
    return must(&mut command, &`doom build (${name})`);
}

function entryOf(name: str, bytes: Vector<u8>): Entry {
    return Entry { name: name.toString(), kind: EntryKind.File, mode: 0o755, modified: 0, bytes: bytes };
}

function pack(files: []Entry): Step<Vector<u8>> { return packZip(files).okOr("the program is too large for an archive".toString()); }

function sign(build: &Build, path: str): Step<void> {
    const command = &build.project.manifest.gui.windows.sign;
    if (command.isEmpty()) { return Ok(); }
    return must(&mut shell(&command.replace("%1", &`"${path.replace("/", "\\")}"`), "."), &`sign ${path}`);
}

// What src/tool/setup/main.dm reads.
function settingsOf(build: &Build, size: u32): String {
    const manifest = &build.project.manifest;
    const gui = &manifest.gui;
    let out = Json.object();
    for (const (name, value) of [
        ("name", &gui.name), ("package", &manifest.package), ("identifier", &gui.identifier), ("version", &manifest.version), ("publisher", &gui.publisher),
        ("homepage", &manifest.homepage),
    ]) { out.set(*name, Json.from(*value)); }
    out.set("schemes", gui.schemes.toJson());
    out.set("files", gui.files.toJson());
    out.set("size", size.toJson());
    return out.toString();
}
