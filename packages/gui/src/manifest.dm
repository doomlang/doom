// The file doom.toml of a program, with the table `[gui]` that describes it.
import { FromJson, Json, ToJson } from "std/json";
import { parse } from "std/toml";

// A kind of file that the program opens.
export struct FileType implements Clone, FromJson, ToJson {
    name: String;
    // Without the dot.
    extensions: Vector<String>;
    // Such as "text/markdown". Without one, the program gets a type of its own.
    type: String = String.new();
}

// The tool that makes the pages, such as Vite.
export struct WebSettings implements Clone, FromJson {
    // Where its commands run.
    directory: String = "web".toString();
    install: String = "npm install".toString();
    develop: String = String.new();
    server: String = String.new();
    build: String = String.new();
    // The finished pages.
    output: String = "web".toString();
}

export struct MacSettings implements Clone, FromJson {
    minimum: String = "11.0".toString();
    // The name of the certificate, such as "Developer ID Application: …".
    identity: String = String.new();
    // The name that `xcrun notarytool store-credentials` has for the account.
    profile: String = String.new();
    entitlements: String = String.new();
    // A program without an icon in the dock.
    background: bool = false;
    // One program for both kinds of processors.
    universal: bool = false;
    // More values for Info.plist.
    plist: Json = Json.Null;
}

export struct LinuxSettings implements Clone, FromJson {
    // More packages that the program needs, by their names in Debian and Fedora.
    deb: Vector<String> = Vector.new();
    rpm: Vector<String> = Vector.new();
}

export struct WindowsSettings implements Clone, FromJson {
    // A command that signs a file, whose path replaces %1.
    sign: String = String.new();
}

export struct UpdateSettings implements Clone, FromJson {
    address: String;
    key: String;
}

export struct GuiSettings implements Clone, FromJson {
    name: String = String.new();
    identifier: String = String.new();
    icon: String = "icon.png".toString();
    publisher: String = String.new();
    copyright: String = String.new();
    category: String = "Utility".toString();
    // Files and directories that come with the program without being part of it.
    resources: Vector<String> = Vector.new();
    // Kinds of addresses that open the program, such as "notes" for notes://.
    schemes: Vector<String> = Vector.new();
    files: Vector<FileType> = Vector.new();
    web: WebSettings = WebSettings {};
    macos: MacSettings = MacSettings {};
    linux: LinuxSettings = LinuxSettings {};
    windows: WindowsSettings = WindowsSettings {};
    updates: UpdateSettings | null = null;
}

struct PackageTable implements FromJson {
    name: String;
    version: String = "0.1.0".toString();
    description: String = String.new();
    homepage: String = String.new();
    license: String = String.new();
}

export struct Manifest implements Clone {
    package: String;
    version: String;
    description: String;
    homepage: String;
    license: String;
    gui: GuiSettings;

    function parse(text: str): Result<Manifest, String> {
        const document = parse(text).mapErr((error) => `doom.toml: ${error}`)?;
        const package = document.get("package").okOr("doom.toml has no [package]".toString())?;
        const about = package.decode<PackageTable>().mapErr((error) => `[package] in doom.toml: ${error}`)?;
        const empty = Json.object();
        const table = document.get("gui") ?? &empty;
        checkNames(table, "gui", KNOWN)?;
        for (const (name, known) of PARTS) { if (table.get(*name) is Some(part)) { checkNames(part, `gui.${*name}`, *known)?; } }
        let gui = table.decode<GuiSettings>().mapErr((error) => `[gui] in doom.toml: ${error}`)?;
        if (gui.name.isEmpty()) { gui.name = about.name.clone(); }
        if (gui.identifier.isEmpty()) { gui.identifier = about.name.clone(); }
        if (gui.publisher.isEmpty()) { gui.publisher = gui.name.clone(); }
        return Ok(Manifest {
            package: about.name, version: about.version, description: about.description, homepage: about.homepage, license: about.license, gui: gui,
        });
    }
}

const KNOWN = "name identifier icon publisher copyright category resources schemes files web macos linux windows updates";
const PARTS: [](str, str) = &[
    ("web", "directory install develop server build output"),
    ("macos", "minimum identity profile entitlements background universal plist"),
    ("linux", "deb rpm"),
    ("windows", "sign"),
    ("updates", "address key"),
];

// A name with a mistake would do nothing without a word.
function checkNames(table: &Json, where: str, known: str): Result<void, String> {
    if (!(table is Object(_))) { return Err(`'${where}' in doom.toml must be a table`); }
    if (table is Object(fields)) {
        for (const name of fields.keys()) {
            if (!known.split(" ").some((item) => item == name)) { return Err(`[${where}] in doom.toml has no setting '${name}', only ${known.replace(" ", ", ")}`); }
        }
    }
    return Ok();
}

test "settings of a program" {
    const found = Manifest.parse("[package]\nname = \"notes\"\n[gui]\nname = \"My Notes\"\n[[gui.files]]\nname = \"Note\"\nextensions = [\"note\"]\n").expect("read");
    assert(found.gui.name == "My Notes" && found.gui.identifier == "notes" && found.version == "0.1.0");
    assert(found.gui.files[0].extensions[0] == "note" && found.gui.web.install == "npm install");
    const wrong = Manifest.parse("[package]\nname = \"a\"\n[gui.web]\nbuidl = \"x\"\n");
    assert(wrong is Err(problem) && problem.contains("no setting 'buidl'"));
    assert(Manifest.parse("[package]\nname = \"a\"\n[gui]\nname = 7\n").isErr());
}
