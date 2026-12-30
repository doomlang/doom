// Colors, marks, and progress for people at a terminal.
//
// Other programs that read the output get plain text and no progress. The
// variables NO_COLOR and CLICOLOR_FORCE decide about colors otherwise.
import { isTerminal, printError, writeAll } from "std/io";
import { environment } from "std/process";
import { Arc, Mutex } from "std/sync";
import { Thread } from "std/thread";
import { sleep, Duration, Instant } from "std/time";

// Puts text into the codes for a color, or leaves it alone.
export struct Style {
    enabled: bool;

    function plain(): Style {
        return Style { enabled: false };
    }

    private function wrap(self: Style, code: str, text: str): String {
        return self.enabled && !text.isEmpty() ? `\x1b[${code}m${text}\x1b[0m` : String.from(text);
    }

    function bold(self: Style, text: str): String { return self.wrap("1", text); }
    function dim(self: Style, text: str): String { return self.wrap("2", text); }
    function red(self: Style, text: str): String { return self.wrap("1;31", text); }
    function green(self: Style, text: str): String { return self.wrap("32", text); }
    function yellow(self: Style, text: str): String { return self.wrap("1;33", text); }
    function cyan(self: Style, text: str): String { return self.wrap("36", text); }

    function good(self: Style): String { return self.green("✓"); }
    function bad(self: Style): String { return self.red("✗"); }
}

function isSet(name: str): bool {
    const value = environment(name);
    return value != null && !value!.isEmpty() && value! != "0";
}

// Whether a person reads an output: 1 for results and 2 for messages.
export function isInteractive(file: i64): bool {
    return isTerminal(file) && environment("TERM") != "dumb";
}

export function styleOf(file: i64): Style {
    if (isSet("NO_COLOR")) { return Style.plain(); }
    return Style { enabled: isSet("CLICOLOR_FORCE") || isInteractive(file) };
}

// "error: ..." for a person or a program.
export function printProblem(message: str): void {
    clear();
    printError(`${styleOf(2).red("error:")} ${message}`);
}

export function printWarning(message: str): void {
    clear();
    printError(`${styleOf(2).yellow("warning:")} ${message}`);
}

// A line about something that worked, which other programs do not need.
export function printSuccess(message: str): void {
    clear();
    if (isInteractive(2)) { printError(`${styleOf(2).good()} ${message}`); }
}

// A time that is short to read.
export function shortTime(time: Duration): String {
    const seconds = time.seconds();
    if (seconds < 0.1) { return `${(seconds * 1000.0).toFixed(0)} ms`; }
    if (seconds < 100.0) { return `${seconds.toFixed(seconds < 10.0 ? 2 : 1)} s`; }
    return `${(seconds / 60.0).toFixed(1)} min`;
}

export function counted(count: usize, name: str): String {
    return `${count} ${name}${count == 1 ? "" : "s"}`;
}

// Progress

struct Line {
    // Changes when the line is cleared, which ends its thread.
    generation: u32;
    active: bool;
    drawn: bool;
    text: String;
    done: usize;
    total: usize;
    frame: usize;
    start: Instant;
}

const FRAMES: [str; 10] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
const BAR = 20 as usize;

let shared: Arc<Mutex<Line>> | null = null;

// Allow progress from now on. Without this call, `show` does nothing.
export function enableProgress(): void {
    if (!isInteractive(2)) { return; }
    const line = Line {
        generation: 0, active: false, drawn: false, text: String.new(), done: 0, total: 0, frame: 0, start: Instant.now(),
    };
    unsafe { shared = Some(Arc.new(Mutex.new(line))); }
}

function current(): Arc<Mutex<Line>> | null {
    return unsafe { shared == null ? null : Some(shared!.share()) };
}

export function hasProgress(): bool {
    return unsafe { shared != null };
}

// Say what happens now. The line appears when it takes long enough to notice.
export function show(text: str): void {
    showCount(text, 0, 0);
}

export function showCount(text: str, done: usize, total: usize): void {
    const place = current();
    if (place == null) { return; }
    let line = place!.get().lock();
    const state = line.getMut();
    // A line that does not fit could not be removed.
    state.text.clear();
    for (const letter of text.chars().take(60)) { state.text.pushChar(letter); }
    state.done = done;
    state.total = total;
    if (state.active) { return; }
    state.active = true;
    state.start = Instant.now();
    const generation = state.generation;
    const own = place!.share();
    const _ = Thread.start(move () => animate(&own, generation));
}

function animate(place: &Arc<Mutex<Line>>, generation: u32): void {
    sleep(Duration.fromMilliseconds(120));
    while (true) {
        {
            let line = place.get().lock();
            const state = line.getMut();
            if (state.generation != generation) { return; }
            state.draw();
        }
        sleep(Duration.fromMilliseconds(80));
    }
}

extend Line {
    private function draw(self: &mut Line): void {
        const style = styleOf(2);
        let out = `\r\x1b[2K${style.cyan(FRAMES[self.frame % FRAMES.length])} ${self.text}`;
        if (self.total > 1) {
            const full = self.done * BAR / self.total;
            out.push(` ${style.cyan("━".repeat(full))}${style.dim("─".repeat(BAR - full))} ${self.done}/${self.total}`);
        }
        const time = self.start.elapsed();
        if (time.seconds() >= 1.0) { out.push(style.dim(` ${time.seconds().toFixed(1)} s`)); }
        const _ = writeAll(2, out.bytes());
        self.frame += 1;
        self.drawn = true;
    }

    private function erase(self: &mut Line): void {
        if (!self.drawn) { return; }
        const _ = writeAll(2, "\r\x1b[2K".bytes());
        self.drawn = false;
    }
}

// Remove the progress line. Call this before other output.
export function clear(): void {
    const place = current();
    if (place == null) { return; }
    let line = place!.get().lock();
    const state = line.getMut();
    state.erase();
    state.active = false;
    state.generation = state.generation.wrappingAdd(1);
}

// Print lines above the progress line, which continues.
export function printAbove(text: str): void {
    const place = current();
    if (place == null) {
        print(text);
        return;
    }
    let line = place!.get().lock();
    line.getMut().erase();
    print(text);
}
