// The command `gui`, which makes and packs programs that use this package.
import { ArgumentParser } from "std/args";
import { args, exit } from "std/process";
import { Style } from "std/terminal";
import { printError } from "std/io";
import { encode } from "std/base64";
import { SigningKey } from "std/crypto";
import { bundle, KEY, merge } from "./tool/bundle.dm";
import { create, NewOptions } from "./tool/create.dm";
import { develop } from "./tool/develop.dm";
import { processor } from "./update.dm";
import { Project, Step } from "./tool/project.dm";

const USAGE = `Desktop applications with HTML, CSS, and JavaScript.

usage: gui COMMAND

  new NAME            make a program
      --template T    plain, vite, react, vue, svelte, solid, or preact
      --manager M     npm, pnpm, yarn, or bun
  dev [ARGUMENT...]   run the program, and start it again after each change
  build               make what this system installs, in target/bundle
  key                 make the keys that sign updates
  updates FILE...     join the files update-*.json of several systems
      --output FILE   where to write, latest.json if nothing else is said
      --notes TEXT    what is new

https://github.com/doomlang/doom/tree/main/packages/gui`;

function main(): void {
    let words = args();
    if (words.isEmpty() || ["help", "--help", "-h"].contains(&words[0].asStr())) {
        println(USAGE);
        return;
    }
    const command = words.removeAt(0);
    if (work(&command, &words) is Err(problem)) {
        printError(&`${Style.of(2).red("error:")} ${problem}`);
        exit(1);
    }
}

function work(command: str, words: []String): Step<void> {
    match (command) {
        "new" => {
            let parser = ArgumentParser.new("gui new", "Make a program.");
            parser.positional("NAME", "name of the program and its directory");
            parser.option("template", "t", "plain, vite, react, vue, svelte, solid, or preact");
            parser.option("manager", "m", "npm, pnpm, yarn, or bun");
            parser.option("local", "", "use a copy of the package gui from this directory");
            parser.parse(words)?;
            const name = parser.get("NAME") ?? return Err("the program needs a name, such as 'gui new notes'".toString());
            return create(name, &NewOptions {
                template: (parser.get("template") ?? "plain").toString(), manager: (parser.get("manager") ?? "npm").toString(),
                local: parser.get("local").map((path) => path.toString()),
            });
        },
        "dev" => { return develop(&Project.find()?, words); },
        "build" => {
            if (!words.isEmpty()) { return Err("'gui build' takes no arguments, everything is in doom.toml".toString()); }
            return bundle(Project.find()?, &processor());
        },
        "key" => {
            const key = SigningKey.new().mapErr((error) => `cannot make a key: ${error}`)?;
            println(`Put this into doom.toml:

[gui.updates]
address = "https://example.com/latest.json"
key = "${encode(&key.publicKey())}"

Keep this secret, and set it as ${KEY} for 'gui build'. Whoever has it can send
updates to everybody, and without it nobody can:

${encode(&key.secret())}`);
            return Ok();
        },
        "updates" => {
            let parser = ArgumentParser.new("gui updates", "Join the files update-*.json of several systems.");
            parser.rest("FILE", "files from 'gui build'");
            parser.option("output", "o", "where to write");
            parser.option("notes", "n", "what is new");
            parser.parse(words)?;
            return merge(parser.all("FILE"), parser.get("output") ?? "latest.json", parser.get("notes") ?? "");
        },
        _ => { return Err(`there is no command '${command}', see 'gui help'`); },
    }
}
