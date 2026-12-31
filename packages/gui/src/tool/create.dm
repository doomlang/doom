// The command `gui new`: a program with pages in plain HTML or from a framework.
import { isLetterOrDigit } from "std/ascii";
import { embedBytes, embedText } from "std/embed";
import { createDirectories, currentDirectory, exists, readText, removeFile, removeTree, writeBytes, writeText } from "std/fs";
import { directory, isAbsolute, join } from "std/path";
import { Style } from "std/terminal";
import { doom, hasProgram, must, quietly, say, shell, Step } from "./project.dm";

const TYPES = embedText("../../doom.d.ts");
const STYLE = embedText("templates/style.css");

// What a framework calls the files that the program brings along.
struct Framework {
    // Of `create-vite`.
    template: str;
    page: str;
    content: str;
    style: str;
}

function frameworkOf(name: str): Framework | null {
    const (template, page, content, style) = match (name) {
        "vite" => ("vanilla-ts", "main.ts", embedText("templates/main.ts.txt"), "style.css"),
        "react" => ("react-ts", "App.tsx", embedText("templates/react.tsx.txt"), "index.css"),
        "vue" => ("vue-ts", "App.vue", embedText("templates/vue.txt"), "style.css"),
        "svelte" => ("svelte-ts", "App.svelte", embedText("templates/svelte.txt"), "app.css"),
        "solid" => ("solid-ts", "App.tsx", embedText("templates/solid.tsx.txt"), "index.css"),
        "preact" => ("preact-ts", "app.tsx", embedText("templates/preact.tsx.txt"), "index.css"),
        _ => { return null; },
    };
    return Some(Framework { template: template, page: page, content: content, style: style });
}

export struct NewOptions {
    template: String;
    // npm, pnpm, yarn, or bun.
    manager: String;
    // A copy of this package, for those who work on it.
    local: String | null;
}

export function create(name: str, options: &NewOptions): Step<void> {
    const isFine = !name.isEmpty() && name[0] >= 'a' && name[0] <= 'z' && name.bytes().every((byte) => isLetterOrDigit(*byte) && !(*byte >= 'A' && *byte <= 'Z') || *byte == '-' || *byte == '_');
    if (!isFine) { return Err("a name has lowercase letters, digits, '-', and '_', and starts with a letter".toString()); }
    if (exists(name)) { return Err(`'${name}' already exists`); }
    const template = options.template.asStr();
    const framework = frameworkOf(template);
    if (template != "plain" && framework == null) {
        return Err(`there is no template '${template}', only plain, vite, react, vue, svelte, solid, and preact`);
    }
    const manager = options.manager.asStr();
    if (!["npm", "pnpm", "yarn", "bun"].contains(&manager)) { return Err(`'${manager}' is none of npm, pnpm, yarn, and bun`); }
    if (framework.isSome() && !hasProgram(manager)) { return Err(`this template needs '${manager}', which comes with https://nodejs.org`); }

    const title = titleOf(name);
    write(&`${name}/src/main.dm`, &embedText("templates/main.dm.txt").replace("OUTPUT", framework == null ? "web" : "web/dist"))?;
    write(&`${name}/.gitignore`, "/target/\nnode_modules/\n/web/dist/\n")?;
    writeBytes(&`${name}/icon.png`, embedBytes("templates/icon.png")).mapErr((error) => `cannot write the icon: ${error}`)?;
    write(&`${name}/doom.toml`, &manifestOf(name, &title, framework.isSome() ? manager : null))?;
    if (&framework is Some(found)) { addPages(name, &title, found, manager)?; } else { addPlainPages(name, &title)?; }

    if (&options.local is Some(path)) {
        const whole = isAbsolute(path) ? path.clone() : join(&currentDirectory().mapErr((error) => `${error}`)?, path);
        const text = readText(&`${name}/doom.toml`).mapErr((error) => `${error}`)?;
        write(&`${name}/doom.toml`, &`${text}\n[dependencies]\ngui = { path = "${whole.replace("\\", "/")}" }\n`)?;
    } else {
        let add = doom();
        for (const word of ["add", "gui"]) { add.arg(*word); }
        add.workingDirectory(name);
        must(&mut add, "doom add gui")?;
    }
    say(`made '${name}'. Start it with:\n\n    cd ${name}\n    gui dev\n\nChange the identifier in doom.toml before you give the program to anybody.`);
    return Ok();
}

function addPlainPages(root: str, title: str): Step<void> {
    write(&`${root}/web/index.html`, &embedText("templates/plain.html").replace("NAME", title))?;
    write(&`${root}/web/style.css`, STYLE)?;
    return write(&`${root}/web/app.js`, embedText("templates/app.js"));
}

function addPages(root: str, title: str, framework: &Framework, manager: str): Step<void> {
    const start = match (manager) {
        "npm" => "npm create --yes vite@latest web --",
        "pnpm" => "pnpm create vite@latest web",
        "yarn" => "yarn create vite web",
        _ => "bun create vite web",
    };
    const text = `${start} --template ${framework.template} --no-interactive`;
    println(Style.of(1).dim(`> ${text}`));
    // What Vite says to do next is not what this program needs.
    const _ = quietly(&mut shell(&text, root), &text)?;
    const web = `${root}/web`;
    if (!exists(&`${web}/package.json`)) { return Err("create-vite made no pages".toString()); }
    // The page of Vite with its pictures makes room for one that calls the program.
    for (const folder of ["assets", "components", "lib"]) { const _ = removeTree(&`${web}/src/${*folder}`); }
    for (const file of ["src/App.css", "src/app.css", "src/counter.ts", "public/icons.svg", "README.md"]) {
        const path = `${web}/${*file}`;
        if (exists(&path)) { const _ = removeFile(&path); }
    }
    write(&`${web}/src/${framework.page}`, &framework.content.replace("NAME", title))?;
    write(&`${web}/src/${framework.style}`, STYLE)?;
    write(&`${web}/src/doom.d.ts`, TYPES)?;
    const page = readText(&`${web}/index.html`).mapErr((error) => `cannot read the page: ${error}`)?;
    const named = page.splitOnce("<title>").andThen((parts) => parts.1.splitOnce("</title>").map((rest) => `${parts.0}<title>${title}</title>${rest.1}`));
    return write(&`${web}/index.html`, &(named ?? page.clone()));
}

function manifestOf(name: str, title: str, manager: str | null): String {
    let text = `[package]
name = "${name}"
version = "0.1.0"
description = "A desktop application"

[build]
console = false

[gui]
name = "${title}"
identifier = "com.example.${name}"
icon = "icon.png"
`;
    if (manager is Some(manager)) {
        const run = manager == "npm" ? "npm run dev --" : manager == "yarn" ? "yarn dev" : `${manager} run dev`;
        text.push(`
[gui.web]
install = "${manager} install"
develop = "${run} --port 5173 --strictPort"
server = "http://localhost:5173"
build = "${manager} run build"
output = "web/dist"
`);
    }
    return text;
}

function titleOf(name: str): String {
    const words = name.replace("_", "-").split("-").filter((word) => !word.isEmpty()).map((word) => `${word[..1].toUpperAscii()}${word[1..]}`).collect();
    return words.asSlice().join(" ");
}

function write(path: str, text: str): Step<void> {
    createDirectories(directory(path)).mapErr((error) => `cannot create '${path}': ${error}`)?;
    return writeText(path, text).mapErr((error) => `cannot write '${path}': ${error}`);
}

test "names of programs" { assert(titleOf("my-notes_app") == "My Notes App"); }
