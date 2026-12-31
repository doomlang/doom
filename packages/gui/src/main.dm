// The command `gui`, which makes and packs programs that use this package.
import { ArgumentParser } from "std/args";
import { args, exit } from "std/process";
import { Style } from "std/terminal";
import { printError } from "std/io";
import { create, NewOptions } from "./tool/create.dm";
import { develop } from "./tool/develop.dm";
import { Project, Step } from "./tool/project.dm";

const USAGE = `Desktop applications with HTML, CSS, and JavaScript.

usage: gui COMMAND

  new NAME            make a program
      --template T    plain, vite, react, vue, svelte, solid, or preact
      --manager M     npm, pnpm, yarn, or bun
  dev [ARGUMENT...]   run the program, and start it again after each change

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
        _ => { return Err(`there is no command '${command}', see 'gui help'`); },
    }
}
