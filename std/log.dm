// Log lines with a level, the time, and named values.
//
//     const log = Logger.new(Level.Info).with("server", "a1");
//     log.info("listening");
//     log.with("port", 8080).warn("no certificate");
//
// Loggers are ordinary values: pass them to the code that needs one. Threads
// can share a logger, and lines do not mix.
import { isTerminal, writeAll } from "./io.dm";
import { writeJsonText } from "./json.dm";
import { DateTime } from "./time.dm";

export enum Level { Debug, Info, Warn, Error, Off }

export struct Logger implements Clone {
    level: Level;
    // Write one JSON object for each line.
    json: bool;
    private file: i64;
    private colors: bool;
    // The named values, ready to write.
    private fields: String;

    // Write to standard error everything from a level on.
    function new(level: Level): Logger {
        return Logger.to(2, level);
    }

    // Write to an open file.
    function to(file: i64, level: Level): Logger {
        return Logger { level: level, json: false, file: file, colors: isTerminal(file), fields: String.new() };
    }

    // The level with a name such as `info`, for settings.
    function levelNamed(name: str): Level | null {
        for (const level of [Level.Debug, Level.Info, Level.Warn, Level.Error, Level.Off]) {
            if (levelName(*level).trim().equalsIgnoreCase(name)) { return *level; }
        }
        return null;
    }

    // A logger that adds a named value to its lines.
    function with<T extends Display>(self: &Logger, name: str, value: T): Logger {
        let logger = self.clone();
        const text = value.toString();
        if (self.json) {
            logger.fields.push(`,${quote(name)}:${quote(&text)}`);
        } else {
            const isPlain = !text.isEmpty() && text.bytes().every((byte) => *byte > ' ' && *byte != '"' && *byte != '=' && *byte != 127);
            logger.fields.push(isPlain ? ` ${name}=${text}` : ` ${name}=${quote(&text)}`);
        }
        return logger;
    }

    // Whether lines of a level are written, to skip expensive messages.
    function enabled(self: &Logger, level: Level): bool {
        return level != Level.Off && level as u32 >= self.level as u32;
    }

    function debug<T extends Display>(self: &Logger, message: T): void {
        if (self.enabled(Level.Debug)) { self.write(Level.Debug, &message.toString()); }
    }

    function info<T extends Display>(self: &Logger, message: T): void {
        if (self.enabled(Level.Info)) { self.write(Level.Info, &message.toString()); }
    }

    function warn<T extends Display>(self: &Logger, message: T): void {
        if (self.enabled(Level.Warn)) { self.write(Level.Warn, &message.toString()); }
    }

    function error<T extends Display>(self: &Logger, message: T): void {
        if (self.enabled(Level.Error)) { self.write(Level.Error, &message.toString()); }
    }

    // The line that a message becomes.
    function line(self: &Logger, level: Level, message: str, time: &DateTime): String {
        const name = levelName(level);
        if (self.json) {
            const plain = name.trim();
            return `{"time":"${time}","level":"${plain}","message":${quote(message)}${self.fields}}\n`;
        }
        // One message stays one line, and cannot send codes to a terminal.
        const isPlain = message.bytes().every((byte) => *byte >= ' ' && *byte != 127 || *byte == '\t');
        const text = isPlain ? message.toString() : escaped(message);
        if (!self.colors) { return `${time} ${name} ${text}${self.fields}\n`; }
        const color = match (level) {
            Debug => "90",
            Info => "32",
            Warn => "33",
            _ => "31",
        };
        return `\x1b[90m${time}\x1b[0m \x1b[${color}m${name}\x1b[0m ${text}\x1b[90m${self.fields}\x1b[0m\n`;
    }

    // A log that cannot be written must not stop the program.
    private function write(self: &Logger, level: Level, message: str): void {
        writeAll(self.file, self.line(level, message, &DateTime.now()).bytes()).ok();
    }
}

// Write control characters like in a program.
function escaped(text: str): String {
    let out = String.new();
    for (const char of text.chars()) {
        match (char) {
            '\n' => { out.push("\\n"); },
            '\r' => { out.push("\\r"); },
            '\t' => { out.push("\t"); },
            0..=31 | 127 => { out.push(char < 16 ? `\\x0${char.toBase(16)}` : `\\x${char.toBase(16)}`); },
            _ => { out.pushChar(char); },
        }
    }
    return out;
}

function quote(text: str): String {
    let out = String.new();
    writeJsonText(text, &mut out);
    return out;
}

function levelName(level: Level): str {
    return match (level) {
        Debug => "DEBUG",
        Info => "INFO ",
        Warn => "WARN ",
        Error => "ERROR",
        Off => "OFF",
    };
}
