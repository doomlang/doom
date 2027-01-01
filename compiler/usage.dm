// The text of `doom help` and of the help for each command.
import { editDistance } from "./distance.dm";
import { Style } from "./terminal.dm";

struct CommandHelp {
    group: str;
    name: str;
    arguments: str;
    summary: str;
    // Names of the options that matter here.
    options: str;
    examples: str;
}

struct OptionHelp {
    name: str;
    value: str;
    summary: str;
}

const BUILD = "-o --release --emit --target --cc --cflag --link --freestanding --jobs --timings --locked --json";
const RUN = "--release --target --runner --cc --cflag --link --timings --locked --json --timeout";

const COMMANDS: [CommandHelp; 32] = [
    CommandHelp { group: "programs", name: "run", arguments: "[FILE] [ARGS]", summary: "build and run a program", options: RUN,
        examples: "doom run\ndoom run app.dm --port 80\ndoom run --release" },
    CommandHelp { group: "programs", name: "build", arguments: "[FILE]", summary: "build a program or library", options: BUILD,
        examples: "doom build --release\ndoom build app.dm -o app\ndoom build --target x86_64-linux-musl --cc \"zig cc\"" },
    CommandHelp { group: "programs", name: "check", arguments: "[FILE]", summary: "report errors without building", options: "--json --target --timings --locked",
        examples: "doom check\ndoom check app.dm --json" },
    CommandHelp { group: "programs", name: "test", arguments: "[FILE | DIR]...", summary: "run the tests in files or directories", options: "--release --target --runner --cc --cflag --link --jobs --timings --locked --json --timeout",
        examples: "doom test\ndoom test src/parser.dm\ndoom test --release" },
    CommandHelp { group: "programs", name: "bench", arguments: "[FILE | DIR]...", summary: "run optimized programs, those in bench/ by default", options: "--target --cc --cflag --link",
        examples: "doom bench\ndoom bench bench/parse.dm" },
    CommandHelp { group: "programs", name: "eval", arguments: "[CODE] [ARGS]", summary: "run a piece of code, or standard input", options: RUN,
        examples: "doom eval '(1..=10).sum()'\ndoom eval - < snippet.dm" },
    CommandHelp { group: "programs", name: "watch", arguments: "COMMAND [ARGS]", summary: "repeat a command whenever a source file changes", options: "",
        examples: "doom watch test\ndoom watch run app.dm" },
    CommandHelp { group: "source files", name: "fmt", arguments: "[FILE | DIR]", summary: "format source files, or report them with --check", options: "--check",
        examples: "doom fmt\ndoom fmt --check src" },
    CommandHelp { group: "source files", name: "fix", arguments: "[FILE]", summary: "apply the fixes that the compiler suggests", options: "",
        examples: "doom fix" },
    CommandHelp { group: "source files", name: "doc", arguments: "[FILE | DIR]...", summary: "describe exported declarations in Markdown", options: "-o",
        examples: "doom doc src -o API.md" },
    CommandHelp { group: "packages", name: "new", arguments: "DIR", summary: "create a package, or a library with --lib", options: "--lib",
        examples: "doom new hello\ndoom new shapes --lib" },
    CommandHelp { group: "packages", name: "init", arguments: "[DIR]", summary: "the same in an existing directory", options: "--lib",
        examples: "doom init" },
    CommandHelp { group: "packages", name: "add", arguments: "NAME[@VERSION]", summary: "add a package of the registry, or from --path DIR or --git URL", options: "--path --git --tag --branch --commit",
        examples: "doom add json\ndoom add json@^1.2\ndoom add json@beta\ndoom add shapes --path ../shapes" },
    CommandHelp { group: "packages", name: "remove", arguments: "NAME", summary: "remove a dependency", options: "", examples: "doom remove json" },
    CommandHelp { group: "packages", name: "update", arguments: "", summary: "move locked dependencies to their newest versions", options: "", examples: "" },
    CommandHelp { group: "packages", name: "tree", arguments: "", summary: "show the packages of a program", options: "", examples: "" },
    CommandHelp { group: "packages", name: "search", arguments: "WORDS", summary: "find packages in the registry", options: "", examples: "doom search http router" },
    CommandHelp { group: "packages", name: "publish", arguments: "", summary: "put the package into the registry, or test it with --check", options: "--check",
        examples: "doom publish --check\ndoom publish" },
    CommandHelp { group: "packages", name: "pack", arguments: "", summary: "write what publish would send into a file", options: "-o", examples: "doom pack\ndoom pack -o shapes.tar.gz" },
    CommandHelp { group: "packages", name: "yank", arguments: "NAME@VERSION", summary: "keep others from choosing a version, --undo restores it", options: "--undo",
        examples: "doom yank json@1.2.0" },
    CommandHelp { group: "packages", name: "login", arguments: "[URL]", summary: "allow this computer to publish, in the browser or with --token", options: "--token",
        examples: "doom login\ndoom login https://registry.example.com\ndoom login --token < token.txt" },
    CommandHelp { group: "packages", name: "install", arguments: "[FILE | NAME[@VERSION]]", summary: "build an optimized program, of this package or of one in the registry, and copy it to ~/.local/bin", options: "--cc --cflag --link --locked",
        examples: "doom install\ndoom install gui" },
    CommandHelp { group: "help and tools", name: "docs", arguments: "[QUERY]", summary: "read the guide, the library reference, and this help", options: "",
        examples: "doom docs guide\ndoom docs std/json\ndoom docs Vector.push\ndoom docs \"http server\"" },
    CommandHelp { group: "help and tools", name: "skill", arguments: "", summary: "teach AI agents DOOM in this package, or everywhere with --global", options: "--global",
        examples: "doom skill\ndoom skill --global" },
    CommandHelp { group: "help and tools", name: "mcp", arguments: "", summary: "serve AI agents over the Model Context Protocol", options: "", examples: "claude mcp add doom -- doom mcp" },
    CommandHelp { group: "help and tools", name: "lsp", arguments: "", summary: "serve editors over standard input and output", options: "", examples: "" },
    CommandHelp { group: "help and tools", name: "doctor", arguments: "", summary: "check the installation", options: "--cc", examples: "" },
    CommandHelp { group: "help and tools", name: "upgrade", arguments: "[VERSION]", summary: "install the newest version of DOOM, or report it with --check", options: "--check",
        examples: "doom upgrade\ndoom upgrade --check\ndoom upgrade 0.5.0" },
    CommandHelp { group: "help and tools", name: "clean", arguments: "", summary: "delete what builds of the package left, and --all the cache", options: "--all",
        examples: "doom clean --all" },
    CommandHelp { group: "help and tools", name: "completions", arguments: "SHELL", summary: "print completions for bash, zsh, or fish", options: "",
        examples: "doom completions zsh > ~/.zfunc/_doom" },
    CommandHelp { group: "help and tools", name: "version", arguments: "", summary: "print the version", options: "", examples: "" },
    CommandHelp { group: "help and tools", name: "help", arguments: "[COMMAND]", summary: "print this help, or that of a command", options: "", examples: "doom help build" },
];

const OPTIONS: [OptionHelp; 28] = [
    OptionHelp { name: "-o", value: "PATH", summary: "output path" },
    OptionHelp { name: "--release", value: "", summary: "optimize" },
    OptionHelp { name: "--json", value: "", summary: "print results and diagnostics as JSON" },
    OptionHelp { name: "--timeout", value: "SECONDS", summary: "stop programs after this time when --json is given" },
    OptionHelp { name: "--emit", value: "KIND", summary: "exe, obj, lib, shared, c, or header" },
    OptionHelp { name: "--target", value: "TRIPLE", summary: "build for another system, such as x86_64-linux-gnu" },
    OptionHelp { name: "--cc", value: "COMMAND", summary: "C compiler, clang by default. Try \"zig cc\" for other systems" },
    OptionHelp { name: "--backend", value: "NAME", summary: "write machine code with \"native\" or through \"c\"" },
    OptionHelp { name: "--runner", value: "COMMAND", summary: "start built programs with a command, such as an emulator" },
    OptionHelp { name: "--cflag", value: "FLAG", summary: "pass a flag to the C compiler" },
    OptionHelp { name: "--link", value: "FILE", summary: "add an object file, library, or linker flag" },
    OptionHelp { name: "--freestanding", value: "", summary: "build without an operating system or C library" },
    OptionHelp { name: "--jobs", value: "COUNT", summary: "run at most COUNT compilers or tests at the same time" },
    OptionHelp { name: "--timings", value: "", summary: "report how long each step takes" },
    OptionHelp { name: "--locked", value: "", summary: "fail instead of changing doom.lock" },
    // From here on, only the help of the commands lists them.
    OptionHelp { name: "--check", value: "", summary: "only report, and change nothing" },
    OptionHelp { name: "--lib", value: "", summary: "create a library instead of a program" },
    OptionHelp { name: "--path", value: "DIR", summary: "use a package in a directory" },
    OptionHelp { name: "--git", value: "URL", summary: "use a package in a git repository" },
    OptionHelp { name: "--tag", value: "NAME", summary: "take this tag of the repository" },
    OptionHelp { name: "--branch", value: "NAME", summary: "take this branch of the repository" },
    OptionHelp { name: "--commit", value: "HASH", summary: "take this commit of the repository" },
    OptionHelp { name: "--version", value: "RANGE", summary: "demand this version of the package" },
    OptionHelp { name: "--undo", value: "", summary: "let others choose the version again" },
    OptionHelp { name: "--token", value: "", summary: "read an access token from standard input" },
    OptionHelp { name: "--all", value: "", summary: "also empty the cache" },
    OptionHelp { name: "--global", value: "", summary: "for all projects of this user" },
    OptionHelp { name: "--help", value: "", summary: "explain a command" },
];
const SHARED = 14 as usize;
const WIDTH = 23 as usize;

// One entry of a list. Colors do not count for the width.
function entry(name: str, arguments: str, summary: str, style: Style, out: &mut String): void {
    const separator = arguments.isEmpty() ? "" : " ";
    const width = name.length + separator.length + arguments.length;
    const space = width < WIDTH ? WIDTH - width : 1;
    out.push(`  ${style.cyan(name)}${separator}${style.dim(arguments)}${" ".repeat(space)}${summary}\n`);
}

export function usage(style: Style): String {
    let out = `${style.bold("usage:")} doom <command> [options]\n`;
    let group = "";
    for (const item of &COMMANDS) {
        if (item.group != group) {
            group = item.group;
            out.push(`\n${style.bold(`${group}:`)}\n`);
        }
        entry(item.name, item.arguments, item.summary, style, &mut out);
    }
    out.push("\nWithout FILE, commands use the package around the current directory, which is\ndescribed by its doom.toml. The file \"-\" stands for standard input.\n");
    out.push(`\n${style.bold("options:")}\n`);
    for (const item of &OPTIONS[..SHARED]) { entry(item.name, item.value, item.summary, style, &mut out); }
    out.push(`\n'doom help COMMAND' explains one command, and 'doom docs' has everything else.\n`);
    return out;
}

// The help for one command, or null when it does not exist.
export function commandUsage(name: str, style: Style): String | null {
    for (const item of &COMMANDS) {
        if (item.name != name) { continue; }
        const separator = item.arguments.isEmpty() ? "" : " ";
        let out = `${style.bold("usage:")} doom ${style.cyan(item.name)}${separator}${item.arguments}${item.options.isEmpty() ? "" : " [options]"}\n\n`;
        out.push(`${item.summary[..1].toUpperAscii()}${item.summary[1..]}.\n`);
        if (!item.options.isEmpty()) {
            out.push(`\n${style.bold("options:")}\n`);
            for (const option of item.options.split(" ")) {
                for (const known of &OPTIONS) { if (known.name == option) { entry(known.name, known.value, known.summary, style, &mut out); } }
            }
        }
        if (!item.examples.isEmpty()) {
            out.push(`\n${style.bold("examples:")}\n`);
            for (const line of item.examples.lines()) { out.push(`  ${style.dim("$")} ${line}\n`); }
        }
        return out;
    }
    return null;
}

// The known word that is closest to a mistyped one, or an empty text.
function nearest(word: str, known: []str): str {
    let best = "";
    let least = word.length / 3 + 2;
    for (const item of known) {
        const distance = editDistance(word, *item);
        if (distance < least) {
            least = distance;
            best = *item;
        }
    }
    return best;
}

export function unknownCommand(name: str): String {
    if (name.endsWith(".dm")) { return `unknown command '${name}', run a file with 'doom run ${name}'`; }
    const near = nearest(name, &COMMANDS.map((item) => item.name));
    return `unknown command '${name}', ${near.isEmpty() ? String.from("see 'doom help'") : `did you mean '${near}'?`}`;
}

export function unknownOption(name: str): String {
    const near = nearest(name, &OPTIONS.map((item) => item.name));
    return `unknown option '${name}', ${near.isEmpty() ? String.from("see 'doom help'") : `did you mean '${near}'?`}`;
}
