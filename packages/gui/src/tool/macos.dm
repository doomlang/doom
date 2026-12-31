// A bundle for macOS, a disk image to install it from, and an archive for updates.
import { gzip } from "std/compress";
import { createDirectories, removeFile, removeTree, symbolicLink } from "std/fs";
import { Json } from "std/json";
import { Command, environment } from "std/process";
import { extractEntries, packTar } from "std/tar";
import { Duration } from "std/time";
import { escapeXml } from "std/xml";
import { Manifest } from "../manifest.dm";
import { Build, compile, entriesOf, OUTPUT, resourceEntries, save } from "./bundle.dm";
import { categoryOf } from "./category.dm";
import { icns } from "./icon.dm";
import { quietly, say, Step } from "./project.dm";

export function bundleMac(build: &mut Build): Step<void> {
    const gui = build.project.manifest.gui.clone();
    const info = infoOf(&build.project.manifest)?;
    const app = `${OUTPUT}/${gui.name.replace("/", "-")}.app`;
    const contents = `${app}/Contents`;
    const program = `${contents}/MacOS/${build.name()}`;
    const minimum = `-mmacosx-version-min=${gui.macos.minimum}`;
    if (gui.macos.universal) { build.processor = "universal".toString(); }
    const both = ["--cflag", minimum.asStr(), "--cflag", "-arch", "--cflag", "arm64", "--cflag", "-arch", "--cflag", "x86_64"];
    compile(build, &program, gui.macos.universal ? &both : &both[..2])?;
    save(&`${contents}/Info.plist`, info.bytes())?;
    save(&`${contents}/Resources/icon.icns`, &icns(&build.icon))?;
    extractEntries(&resourceEntries(build, "")?, &`${contents}/Resources`).mapErr((error) => `cannot copy the resources: ${error}`)?;

    const identity = gui.macos.identity.isEmpty() ? environment("DOOM_GUI_IDENTITY") ?? String.new() : gui.macos.identity.clone();
    sign(&app, &identity, &gui.macos.entitlements)?;
    say(`wrote ${app}`);
    const notary = notaryArguments(&gui.macos.profile);
    if (!identity.isEmpty() && !notary.isEmpty()) {
        const packed = `${OUTPUT}/notarize.zip`;
        const _ = quietly(&mut commandOf(["/usr/bin/ditto", "-c", "-k", "--keepParent", &app, &packed]), "ditto")?;
        notarize(&packed, &app, &notary)?;
        const _ = removeFile(&packed);
    } else {
        println(identity.isEmpty()
            ? "the program has no signature of a developer, so other computers warn about it"
            : "the program is not notarized, so other computers warn about it");
    }

    const image = build.fileFor(".dmg");
    makeImage(&app, &gui.name, &image)?;
    if (!identity.isEmpty()) {
        const _ = quietly(&mut commandOf(["codesign", "--force", "--timestamp", "--sign", &identity, &image]), "codesign")?;
        if (!notary.isEmpty()) { notarize(&image, &image, &notary)?; }
    }
    build.add(&image, null);

    const archive = build.fileFor(".app.tar.gz");
    const tar = packTar(&entriesOf(&app, &app[OUTPUT.length + 1..])?) ?? return Err("the program is too large for an archive".toString());
    save(&archive, &gzip(&tar))?;
    build.files.push((archive.clone(), Some(gui.macos.universal ? "macos-arm64".toString() : `macos-${build.processor}`)));
    // Both kinds of processors ask for their own name.
    if (gui.macos.universal) { build.files.push((archive.clone(), Some("macos-x86_64".toString()))); }
    say(`wrote ${archive}`);
    return Ok();
}

function commandOf(words: []str): Command {
    let command = Command.new(words[0]);
    for (const word of words[1..]) { command.arg(*word); }
    return command;
}

// Processors of Apple only start programs with some signature. "-" is one without
// a developer.
function sign(path: str, identity: str, entitlements: str): Step<void> {
    let command = commandOf(["codesign", "--force", "--sign", identity.isEmpty() ? "-" : identity]);
    if (!identity.isEmpty()) { for (const word of ["--options", "runtime", "--timestamp"]) { command.arg(*word); } }
    if (!entitlements.isEmpty()) {
        command.arg("--entitlements");
        command.arg(entitlements);
    }
    command.arg(path);
    const _ = quietly(&mut command, "codesign")?;
    return Ok();
}

// The account for notarytool: a profile in the keychain, or variables on machines
// that build for others.
function notaryArguments(profile: str): Vector<String> {
    if (!profile.isEmpty()) { return Vector.of(["--keychain-profile".toString(), profile.toString()]); }
    const (id, password, team) = (environment("APPLE_ID"), environment("APPLE_PASSWORD"), environment("APPLE_TEAM_ID"));
    if (id is Some(id) && password is Some(password) && team is Some(team)) {
        return Vector.of(["--apple-id".toString(), id, "--password".toString(), password, "--team-id".toString(), team]);
    }
    return Vector.new();
}

function notarize(file: str, target: str, account: []String): Step<void> {
    println("waiting for Apple to check the program, which takes some minutes");
    let command = commandOf(["xcrun", "notarytool", "submit", file, "--wait"]);
    for (const word of account) { command.arg(word); }
    const answer = quietly(&mut command, "notarytool", Duration.fromSeconds(3600))?;
    if (!answer.contains("status: Accepted")) { return Err(`Apple did not accept the program\n${answer}`); }
    const _ = quietly(&mut commandOf(["xcrun", "stapler", "staple", target]), "stapler")?;
    return Ok();
}

// A window with the program and the directory to drag it to.
function makeImage(app: str, name: str, image: str): Step<void> {
    const folder = `${OUTPUT}/image`;
    createDirectories(&folder).mapErr((error) => `cannot create '${folder}': ${error}`)?;
    const _ = quietly(&mut commandOf(["/bin/cp", "-R", app, &folder]), "cp")?;
    symbolicLink("/Applications", &`${folder}/Applications`).mapErr((error) => `cannot create a link: ${error}`)?;
    const words = ["hdiutil", "create", "-volname", name, "-srcfolder", &folder, "-ov", "-fs", "HFS+", "-format", "UDZO", image];
    let result = quietly(&mut commandOf(&words), "hdiutil");
    // It fails now and then while another program looks at the files.
    for (const _ of 0..3) { if (result.isErr()) { result = quietly(&mut commandOf(&words), "hdiutil"); } }
    const _ = removeTree(&folder);
    return result.map((_) => {});
}

// Info.plist

function infoOf(manifest: &Manifest): Step<String> {
    const gui = &manifest.gui;
    let info = Json.object();
    const text = (value: str): Json => Json.from(value);
    // Letters after the numbers of a version are not allowed here.
    const number = manifest.version[..manifest.version.indexOf("-") ?? manifest.version.length];
    for (const (name, value) of [
        ("CFBundleName", gui.name.asStr()), ("CFBundleDisplayName", gui.name.asStr()), ("CFBundleIdentifier", gui.identifier.asStr()),
        ("CFBundleExecutable", manifest.package.asStr()), ("CFBundleIconFile", "icon"), ("CFBundlePackageType", "APPL"),
        ("CFBundleInfoDictionaryVersion", "6.0"), ("CFBundleShortVersionString", number), ("CFBundleVersion", number),
        ("LSMinimumSystemVersion", gui.macos.minimum.asStr()), ("LSApplicationCategoryType", &`public.app-category.${categoryOf(&gui.category)?.macos}`),
        ("NSHumanReadableCopyright", gui.copyright.asStr()),
    ]) { if (!value.isEmpty()) { info.set(*name, text(*value)); } }
    info.set("NSHighResolutionCapable", Json.Bool(true));
    if (gui.macos.background) { info.set("LSUIElement", Json.Bool(true)); }
    if (!gui.schemes.isEmpty()) {
        let kind = Json.object();
        kind.set("CFBundleURLName", text(&gui.identifier));
        kind.set("CFBundleURLSchemes", gui.schemes.toJson());
        info.set("CFBundleURLTypes", Json.Array(Vector.of([kind])));
    }
    let (kinds, own) = (Json.array(), Json.array());
    for (const file of &gui.files) {
        const first = file.extensions.get(0).okOr(`the kind of file '${file.name}' needs an extension`)?;
        const name = `${gui.identifier}.${first}`;
        let kind = Json.object();
        kind.set("CFBundleTypeName", text(&file.name));
        kind.set("CFBundleTypeRole", text("Editor"));
        kind.set("LSHandlerRank", text(file.type.isEmpty() ? "Owner" : "Alternate"));
        if (file.type.isEmpty()) {
            // A type that nobody else knows
            kind.set("LSItemContentTypes", Vector.of([name.clone()]).toJson());
            let (declared, endings) = (Json.object(), Json.object());
            endings.set("public.filename-extension", file.extensions.toJson());
            declared.set("UTTypeIdentifier", text(&name));
            declared.set("UTTypeDescription", text(&file.name));
            declared.set("UTTypeConformsTo", Vector.of(["public.data".toString()]).toJson());
            declared.set("UTTypeTagSpecification", endings);
            own.push(declared);
        } else {
            kind.set("CFBundleTypeExtensions", file.extensions.toJson());
            kind.set("CFBundleTypeMIMETypes", Vector.of([file.type.clone()]).toJson());
        }
        kinds.push(kind);
    }
    if (kinds.count() > 0) { info.set("CFBundleDocumentTypes", kinds); }
    if (own.count() > 0) { info.set("UTExportedTypeDeclarations", own); }
    if (&gui.macos.plist is Object(fields)) { for (const (name, value) of fields) { info.set(name, value.clone()); } }
    let out = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
`;
    writeValue(&info, 0, &mut out);
    out.push("</plist>\n");
    return Ok(out);
}

function writeValue(value: &Json, depth: usize, out: &mut String): void {
    const space = "    ".repeat(depth);
    match (value) {
        Null => {},
        Bool(isSet) => out.push(*isSet ? `${space}<true/>\n` : `${space}<false/>\n`),
        Int(number) => out.push(`${space}<integer>${number}</integer>\n`),
        Number(number) => out.push(`${space}<real>${number}</real>\n`),
        Text(text) => out.push(`${space}<string>${escapeXml(text)}</string>\n`),
        Array(items) => {
            out.push(`${space}<array>\n`);
            for (const item of items) { writeValue(item, depth + 1, out); }
            out.push(`${space}</array>\n`);
        },
        Object(fields) => {
            out.push(`${space}<dict>\n`);
            for (const (name, item) of fields) {
                out.push(`${space}    <key>${escapeXml(name)}</key>\n`);
                writeValue(item, depth + 1, out);
            }
            out.push(`${space}</dict>\n`);
        },
    }
}

test "Info.plist" {
    const manifest = Manifest.parse("[package]\nname = \"notes\"\nversion = \"1.2.0-beta.1\"\n[gui]\nname = \"Notes & More\"\nschemes = [\"notes\"]\n[[gui.files]]\nname = \"Note\"\nextensions = [\"note\"]\n[gui.macos]\nplist = { NSCameraUsageDescription = \"Scans\" }\n").expect("read");
    const text = infoOf(&manifest).expect("write");
    for (const part of ["<string>Notes &amp; More</string>", "<string>1.2.0</string>", "<string>notes.note</string>", "<key>NSCameraUsageDescription</key>\n    <string>Scans</string>"]) {
        assert(text.contains(*part), *part);
    }
}
