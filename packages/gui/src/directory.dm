// Where a program keeps its files on each system.
import { isLetterOrDigit } from "std/ascii";
import { createDirectories, readText, writeAtomic } from "std/fs";
import { FromJson, Json, ToJson } from "std/json";
import { IoError, System, system } from "std/os";
import { environment } from "std/process";
import { Rc } from "std/box";
import { Slot } from "./slot.dm";

export enum Directory {
    // Files that the program makes for the user.
    Data,
    Config,
    // What the program can make again. The system or the user may delete it.
    Cache,
    Logs,
}

// The directory of a program, which is created when it is missing.
export function directoryOf(kind: Directory, identifier: str): Result<String, IoError> {
    const path = pathOf(&kind, identifier) ?? return Err(IoError.NotFound);
    createDirectories(&path)?;
    return Ok(path);
}

function from(variable: str): String | null { return environment(variable).filter((value) => !value.isEmpty()); }

function pathOf(kind: &Directory, identifier: str): String | null {
    if (system() == System.Windows) {
        const root = from(kind is Config ? "APPDATA" : "LOCALAPPDATA")?;
        const base = `${root.replace("\\", "/")}/${identifier}`;
        return Some(match (kind) { Data => base, Config => base, Cache => `${base}/Cache`, Logs => `${base}/Logs` });
    }
    const home = from("HOME")?;
    if (system() == System.MacOs) {
        const part = match (kind) { Data => "Application Support", Config => "Application Support", Cache => "Caches", Logs => "Logs" };
        return Some(`${home}/Library/${part}/${identifier}`);
    }
    const (variable, usual) = match (kind) {
        Data => ("XDG_DATA_HOME", ".local/share"),
        Config => ("XDG_CONFIG_HOME", ".config"),
        Cache => ("XDG_CACHE_HOME", ".cache"),
        Logs => ("XDG_STATE_HOME", ".local/state"),
    };
    return Some(`${from(variable) ?? `${home}/${usual}`}/${identifier}`);
}

// Values that stay when the program ends, in a JSON file.
export struct Settings {
    readonly path: String;
    private values: Rc<Slot<Json>>;

    // A file that is missing or damaged gives empty settings.
    function load(path: str): Settings {
        const found = readText(path).ok().andThen((text) => Json.parse(&text).ok());
        const values = found is Some(json) && json is Object(_) ? json : Json.object();
        return Settings { path: path.toString(), values: Rc.new(Slot.new(values)) };
    }

    // A handle of the same settings.
    function share(self: &Settings): Settings { return Settings { path: self.path.clone(), values: self.values.share() }; }

    // The value with this name, or null when it is missing or has another type.
    function get<T extends FromJson>(self: &Settings, name: str): T | null {
        return self.values.get().get().get(name).andThen((value) => value.decode<T>().ok());
    }

    // Change a value, and write the file at once.
    function set<T extends ToJson>(self: &Settings, name: str, value: &T): Result<void, IoError> {
        self.values.get().get().set(name, value.toJson());
        return self.write();
    }

    function remove(self: &Settings, name: str): Result<void, IoError> {
        self.values.get().get().set(name, Json.Null);
        return self.write();
    }

    private function write(self: &Settings): Result<void, IoError> {
        return writeAtomic(&self.path, self.values.get().get().pretty(2).bytes());
    }
}

// Names of files and directories cannot have every character.
export function safeName(text: str): String {
    let name = String.new();
    for (const char of text.chars()) {
        const isFine = char < 128 && isLetterOrDigit(char as u8) || char == '-' || char == '_' || char == '.';
        if (isFine) { name.pushChar(char); } else if (!name.isEmpty() && !name.endsWith("-")) { name.push("-"); }
    }
    while (name.endsWith("-") || name.endsWith(".")) { const _ = name.pop(); }
    return name.isEmpty() ? "program".toString() : name;
}
