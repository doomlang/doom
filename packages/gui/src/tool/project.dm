// The program that a command works on, and other programs that help with it.
import { exists, isDirectory, readBytes, readText } from "std/fs";
import { System, system } from "std/os";
import { Command, environment, Stream } from "std/process";
import { Duration } from "std/time";
import { Style } from "std/terminal";
import { Manifest } from "../manifest.dm";
import { decode, Picture } from "./png.dm";

export type Step<T> = Result<T, String>;

export struct Project {
    // The directory with doom.toml. Commands run in it, so paths are short.
    root: String;
    manifest: Manifest;

    // The program of the current directory.
    function find(): Step<Project> {
        const text = readText("doom.toml").mapErr((_) => "there is no doom.toml here, start with 'gui new NAME'".toString())?;
        return Ok(Project { root: ".".toString(), manifest: Manifest.parse(&text)? });
    }

    // Whether a tool such as Vite makes the pages.
    function hasTool(self: &Project): bool { return !self.manifest.gui.web.develop.isEmpty(); }

    // Install what the tool for the pages needs, the first time.
    function prepare(self: &Project): Step<void> {
        const web = &self.manifest.gui.web;
        if (!exists(&`${web.directory}/package.json`) || exists(&`${web.directory}/node_modules`)) { return Ok(); }
        return must(&mut shell(&web.install, &web.directory), &web.install);
    }

    function icon(self: &Project): Step<Picture> {
        const path = &self.manifest.gui.icon;
        const bytes = readBytes(path).mapErr((error) => `cannot read the icon '${path}': ${error}`)?;
        const picture = decode(&bytes).mapErr((problem) => `${path}: ${problem}`)?;
        if (picture.width != picture.height) { return Err(`${path}: an icon needs the same width and height`); }
        if (picture.width < 256) { return Err(`${path}: an icon needs at least 256 dots on each side, better 1024`); }
        return Ok(picture);
    }
}

// The compiler, which the variable DOOM can name.
export function doom(): Command { return Command.new(&(environment("DOOM") ?? "doom".toString())); }

// A command as somebody would type it.
export function shell(text: str, folder: str): Command {
    let command = Command.new(system() == System.Windows ? "cmd" : "/bin/sh");
    if (system() == System.Windows) {
        for (const word of ["/d", "/s", "/c"]) { command.arg(*word); }
        command.rawArg(&`"${text}"`);
    } else {
        command.arg("-c");
        command.arg(text);
    }
    command.workingDirectory(folder);
    return command;
}

// Run a program that has to succeed.
export function must(command: &mut Command, name: str): Step<void> {
    println(Style.of(1).dim(`> ${name}`));
    const status = command.run().mapErr((error) => `cannot start '${name}': ${error}`)?;
    return status == 0 ? Ok() : Err(`'${name}' ended with status ${status}`);
}

// Run a program and only show what it says if it fails.
export function quietly(command: &mut Command, name: str, limit: Duration = Duration.fromSeconds(600)): Step<String> {
    const done = command.capture(Some([]), limit).mapErr((error) => `cannot start '${name}': ${error}`)?;
    const text = String.fromUtf8Lossy(&done.stdout);
    if (done.status == Some(0)) { return Ok(text); }
    const problem = `${text}${String.fromUtf8Lossy(&done.stderr)}`;
    return Err(done.status == null ? `'${name}' took too long\n${problem}` : `'${name}' failed\n${problem.trim()}`);
}

export function hasProgram(name: str): bool {
    let command = Command.new(system() == System.Windows ? "where" : "/usr/bin/env");
    if (system() != System.Windows) {
        for (const word of ["sh", "-c", "command -v \"$0\" >/dev/null"]) { command.arg(*word); }
    }
    command.arg(name);
    command.stdout(Stream.Discard);
    command.stderr(Stream.Discard);
    return command.run() == Ok(0);
}

export function say(text: str): void { println(`${Style.of(1).green("✓")} ${text}`); }

export function isFolder(path: str): bool { return exists(path) && isDirectory(path); }
