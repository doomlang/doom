// Time zones, with the offsets of the past and the rules for the future.
//
// The zones come from the database of the system: the files in
// /usr/share/zoneinfo, or in the directory that `TZDIR` names, and the ICU
// library on Windows 10 and later. A program can also bring a file of the
// database and use `fromBytes`.
//
//     const zone = TimeZone.load("Europe/Berlin")?;
//     println(zone.at(&DateTime.now()));
import { readBytes } from "./fs.dm";
import { IoError, System, checkStatus, system } from "./os.dm";
import { environment } from "./process.dm";
import { DateTime, daysInMonth, isLeapYear } from "./time.dm";

extern "C" {
    function doom_rt_zone(name: *const u8, length: usize, out: *mut i64, limit: usize): i64;
}

// How far local time is ahead of UTC.
export struct ZoneOffset implements Clone, Display, Equal {
    // Negative to the west of Greenwich.
    seconds: i32;
    // Whether this is summer time.
    isDaylight: bool;
    // Such as "CET". Empty where the system does not know one.
    abbreviation: String;

    function equals(self: &ZoneOffset, other: &ZoneOffset): bool {
        return self.seconds == other.seconds && self.isDaylight == other.isDaylight && self.abbreviation == other.abbreviation;
    }

    // Such as "+02:00".
    function format(self: &ZoneOffset, out: &mut String): void {
        const size = self.seconds < 0 ? -self.seconds : self.seconds;
        out.push(self.seconds < 0 ? "-" : "+");
        pair(size / 3600, out);
        out.push(":");
        pair(size / 60 % 60, out);
        if (size % 60 != 0) {
            out.push(":");
            pair(size % 60, out);
        }
    }
}

function pair(value: i32, out: &mut String): void {
    if (value < 10) { out.push("0"); }
    out.push(`${value}`);
}

// From this moment on an offset is in use.
struct Change implements Clone {
    seconds: i64;
    // Index into the offsets of the zone.
    offset: usize;
}

export struct TimeZone implements Clone {
    // Such as "Europe/Berlin".
    readonly name: String;
    private offsets: Vector<ZoneOffset>;
    // Sorted. The first offset is also in use before the first change.
    private changes: Vector<Change>;
    // For the time after the last change.
    private rule: Rule | null;

    function utc(): TimeZone {
        return fixedZone("UTC", 0, "UTC");
    }

    // A zone that never changes. `seconds` is positive to the east.
    @caller
    function fixed(seconds: i32): TimeZone {
        assert(seconds > -90000 && seconds < 90000, "an offset is less than 25 hours");
        const offset = ZoneOffset { seconds: seconds, isDaylight: false, abbreviation: String.new() };
        const name = offset.toString();
        return fixedZone(&name, seconds, "");
    }

    // Look up a zone by the name that the IANA gave it. Fails with `NotFound`
    // for unknown names, and `Unsupported` on systems without zones.
    function load(name: str): Result<TimeZone, IoError> {
        if (name == "UTC") { return Ok(TimeZone.utc()); }
        if (!isZoneName(name)) { return Err(IoError.NotFound); }
        const directory = environment("TZDIR");
        if (system() == System.Windows && directory == null) { return systemZone(name); }
        const own = directory ?? String.from("/usr/share/zoneinfo");
        const places: [str; 4] = [own.asStr(), "/usr/lib/zoneinfo", "/usr/share/lib/zoneinfo", "/etc/zoneinfo"];
        for (const place of &places) {
            match (readBytes(`${place}/${name}`)) {
                Ok(bytes) => { return TimeZone.fromBytes(name, &bytes).okOr(IoError.InvalidData); },
                Err(_) => {},
            }
        }
        return Err(IoError.NotFound);
    }

    // The zone of the user: the one that `TZ` names, or that of the system.
    function local(): Result<TimeZone, IoError> {
        const wanted = environment("TZ");
        if (wanted != null) {
            const wanted = wanted!;
            const name = wanted.startsWith(":") ? wanted[1..] : wanted.asStr();
            if (name.isEmpty()) { return Ok(TimeZone.utc()); }
            if (name.startsWith("/")) { return TimeZone.fromBytes("local", &readBytes(name)?).okOr(IoError.InvalidData); }
            const found = TimeZone.load(name);
            if (found.isOk()) { return found; }
            return TimeZone.fromRule(name).okOr(IoError.NotFound);
        }
        if (system() == System.Windows) { return systemZone(""); }
        // Small containers have no such file, and use UTC.
        const bytes = readBytes("/etc/localtime");
        if (bytes.isErr()) { return Ok(TimeZone.utc()); }
        return TimeZone.fromBytes("local", &bytes?).okOr(IoError.InvalidData);
    }

    // Read a file of the database, in the format of RFC 9636.
    function fromBytes(name: str, bytes: []u8): TimeZone | null {
        return readZone(name, bytes);
    }

    // A zone from a rule of POSIX, such as "CET-1CEST,M3.5.0,M10.5.0/3".
    function fromRule(text: str): TimeZone | null {
        const rule = Rule.parse(text);
        if (rule == null) { return null; }
        const rule = rule!;
        return TimeZone { name: String.from(text), offsets: Vector.from([rule.standard.clone()]), changes: Vector.new(), rule: Some(rule) };
    }

    // The offset at a time in UTC.
    function offsetAt(self: &TimeZone, time: &DateTime): ZoneOffset {
        return self.offsetOf(time.unixSeconds());
    }

    private function offsetOf(self: &TimeZone, seconds: i64): ZoneOffset {
        // The number of changes until then.
        let (low, high) = (0 as usize, self.changes.length);
        while (low < high) {
            const middle = (low + high) / 2;
            if (self.changes[middle].seconds <= seconds) { low = middle + 1; } else { high = middle; }
        }
        if (low == self.changes.length) {
            match (&self.rule) {
                Some(rule) => { return rule.offsetOf(seconds); },
                None => {},
            }
        }
        return self.offsets[low == 0 ? 0 : self.changes[low - 1].offset].clone();
    }

    // What clocks in this zone show at a time in UTC.
    function at(self: &TimeZone, time: &DateTime): ZonedTime {
        const offset = self.offsetAt(time);
        return ZonedTime { utc: *time, local: time.plusSeconds(offset.seconds as i64), offset: offset };
    }

    // The time at which clocks in this zone show a date and time. When clocks
    // are set back, some times happen twice, and the result is the first one.
    // Times that are skipped move forward by the length of the gap.
    function resolve(self: &TimeZone, local: &DateTime): ZonedTime {
        const seconds = local.unixSeconds();
        // Offsets are less than a day, so these are the ones around it.
        const before = self.offsetOf(seconds - 90000).seconds as i64;
        const after = self.offsetOf(seconds + 90000).seconds as i64;
        const first = seconds - before;
        if (self.offsetOf(first).seconds as i64 == before) { return self.at(&local.plusSeconds(-before)); }
        const second = seconds - after;
        if (self.offsetOf(second).seconds as i64 == after) { return self.at(&local.plusSeconds(-after)); }
        return self.at(&local.plusSeconds(-before));
    }

    // Whether clocks in this zone skip a date and time, or show it twice.
    function isAmbiguous(self: &TimeZone, local: &DateTime): bool {
        const seconds = local.unixSeconds();
        const before = self.offsetOf(seconds - 90000).seconds as i64;
        const after = self.offsetOf(seconds + 90000).seconds as i64;
        if (before == after) { return false; }
        const early = self.offsetOf(seconds - before).seconds as i64 == before;
        return early == (self.offsetOf(seconds - after).seconds as i64 == after);
    }
}

// A moment, and what clocks somewhere show then.
export struct ZonedTime implements Clone, Display, Equal, Ordered {
    utc: DateTime;
    // The fields of this one are local time.
    local: DateTime;
    offset: ZoneOffset;

    function clone(self: &ZonedTime): ZonedTime {
        return ZonedTime { utc: self.utc, local: self.local, offset: self.offset.clone() };
    }

    // Equal when they are the same moment, wherever that is.
    function equals(self: &ZonedTime, other: &ZonedTime): bool {
        return self.utc == other.utc;
    }

    function compare(self: &ZonedTime, other: &ZonedTime): i32 {
        return self.utc.compare(&other.utc);
    }

    // RFC 3339, such as "2024-05-01T14:30:00+02:00".
    function format(self: &ZonedTime, out: &mut String): void {
        const text = self.local.toString();
        out.push(text[..text.length - 1]);
        self.offset.format(out);
    }
}

function fixedZone(name: str, seconds: i32, abbreviation: str): TimeZone {
    const offset = ZoneOffset { seconds: seconds, isDaylight: false, abbreviation: String.from(abbreviation) };
    return TimeZone { name: String.from(name), offsets: Vector.from([offset]), changes: Vector.new(), rule: null };
}

// Names lead to files, so they must stay inside the directory.
function isZoneName(name: str): bool {
    if (name.isEmpty() || name.length > 255) { return false; }
    for (const part of name.split("/")) { if (part.isEmpty() || part.startsWith(".")) { return false; } }
    return name.bytes().every((byte) => match (*byte) {
        'a'..='z' | 'A'..='Z' | '0'..='9' | '/' | '-' | '+' | '_' | '.' => true,
        _ => false,
    });
}

// Ask the library of the system for every change.
function systemZone(name: str): Result<TimeZone, IoError> {
    let words = Vector<i64>.new();
    words.resize(3 * 1024, 0);
    const pointer = words.asMutSlice().pointer;
    const count = checkStatus(unsafe { doom_rt_zone(name.pointer, name.length, pointer, 1024) })? as usize;
    let zone = TimeZone { name: String.from(name.isEmpty() ? "local" : name), offsets: Vector.new(), changes: Vector.new(), rule: null };
    for (const i of 0..count) {
        const offset = ZoneOffset { seconds: words[i * 3 + 1] as i32, isDaylight: words[i * 3 + 2] != 0, abbreviation: String.new() };
        const index = place(&mut zone.offsets, offset);
        if (i != 0) { zone.changes.push(Change { seconds: words[i * 3], offset: index }); }
    }
    return zone.offsets.isEmpty() ? Err(IoError.NotFound) : Ok(zone);
}

// The index of an offset, after adding it when it is new.
function place(offsets: &mut Vector<ZoneOffset>, offset: ZoneOffset): usize {
    for (const i of 0..offsets.length) { if (offsets[i] == offset) { return i; } }
    offsets.push(offset);
    return offsets.length - 1;
}

const HEADER: usize = 44;

struct Counts {
    leaps: usize;
    changes: usize;
    offsets: usize;
    letters: usize;
    // The two kinds of flags that only POSIX rules without dates need.
    flags: usize;

    function read(bytes: []u8): Counts | null {
        if (bytes.length < HEADER || bytes[..4] != "TZif".bytes()) { return null; }
        const numbers = [number(bytes, 20, 4), number(bytes, 24, 4), number(bytes, 28, 4), number(bytes, 32, 4), number(bytes, 36, 4), number(bytes, 40, 4)];
        for (const count of &numbers) { if (*count < 0 || *count > 100000) { return null; } }
        return Counts {
            flags: (numbers[0] + numbers[1]) as usize, leaps: numbers[2] as usize, changes: numbers[3] as usize, offsets: numbers[4] as usize,
            letters: numbers[5] as usize,
        };
    }

    // The size of the data for times of a number of bytes.
    function size(self: &Counts, time: usize): usize {
        return self.changes * (time + 1) + self.offsets * 6 + self.letters + self.leaps * (time + 4) + self.flags;
    }
}

// A signed number with the highest byte first.
function number(bytes: []u8, at: usize, size: usize): i64 {
    let value: i64 = bytes[at] >= 128 ? -1 : 0;
    for (const byte of bytes[at..at + size]) { value = value << 8 | *byte as i64; }
    return value;
}

function readZone(name: str, bytes: []u8): TimeZone | null {
    const first = Counts.read(bytes);
    if (first == null) { return null; }
    let (counts, time, rest) = (first!, 4 as usize, bytes);
    if (bytes[4] >= '2') {
        // The times of the first part have only 32 bits, so a second follows.
        const start = HEADER + counts.size(4);
        if (start > bytes.length) { return null; }
        rest = bytes[start..];
        const next = Counts.read(rest);
        if (next == null) { return null; }
        counts = next!;
        time = 8;
    }
    const end = HEADER + counts.size(time);
    if (rest.length < end || counts.offsets == 0) { return null; }
    const kinds = HEADER + counts.changes * time;
    const table = kinds + counts.changes;
    const letters = rest[table + counts.offsets * 6..table + counts.offsets * 6 + counts.letters];
    let zone = TimeZone { name: String.from(name), offsets: Vector.new(), changes: Vector.new(), rule: null };
    for (const i of 0..counts.offsets) {
        const at = table + i * 6;
        const start = rest[at + 5] as usize;
        let stop = start;
        while (stop < letters.length && letters[stop] != 0) { stop += 1; }
        const seconds = number(rest, at, 4);
        if (start >= letters.length || seconds < -90000 || seconds > 93600) { return null; }
        const abbreviation = String.fromUtf8(letters[start..stop]);
        if (abbreviation == null) { return null; }
        zone.offsets.push(ZoneOffset { seconds: seconds as i32, isDaylight: rest[at + 4] != 0, abbreviation: abbreviation! });
    }
    for (const i of 0..counts.changes) {
        const change = Change { seconds: number(rest, HEADER + i * time, time), offset: rest[kinds + i] as usize };
        if (change.offset >= counts.offsets || i > 0 && zone.changes[i - 1].seconds >= change.seconds) { return null; }
        zone.changes.push(change);
    }
    if (time == 8 && rest.length > end + 1) {
        const text = String.fromUtf8(rest[end..]);
        if (text == null) { return null; }
        const text = text!;
        if (!text.startsWith("\n")) { return null; }
        const line = text[1..][..text[1..].indexOf("\n") ?? 0];
        if (!line.isEmpty()) {
            zone.rule = Rule.parse(line);
            if (zone.rule.isNone()) { return null; }
        }
    }
    return zone;
}

enum Day implements Clone {
    // From 1 to 365, without counting the 29th of February.
    Common(day: i64),
    // From 0 to 365.
    Any(day: i64),
    // A day of the week in the first to fourth, or for 5 the last, week.
    Week(month: u32, week: u32, day: u32),
}

struct Turn implements Clone {
    day: Day;
    // Seconds after midnight, which can be on another day.
    time: i64;

    // Seconds since the epoch, on the clocks before the change.
    function inYear(self: &Turn, year: i32): i64 {
        const start = DateTime { year: year, month: 1, day: 1, hour: 0, minute: 0, second: 0, nanosecond: 0 };
        const days = match (&self.day) {
            Common(day) => *day - 1 + (isLeapYear(year) && *day >= 60 ? 1 : 0),
            Any(day) => *day,
            Week(month, week, day) => {
                const first = DateTime { year: year, month: *month, day: 1, hour: 0, minute: 0, second: 0, nanosecond: 0 };
                let date = 1 + (*day + 7 - first.weekday()) % 7 + (*week - 1) * 7;
                while (date > daysInMonth(year, *month)) { date -= 7; }
                (first.unixSeconds() - start.unixSeconds()) / 86400 + date as i64 - 1
            },
        };
        return start.unixSeconds() + days * 86400 + self.time;
    }
}

struct Rule implements Clone {
    standard: ZoneOffset;
    // Summer time with its start and end, which is before the start in the
    // south.
    summer: (ZoneOffset, Turn, Turn) | null;

    function offsetOf(self: &Rule, seconds: i64): ZoneOffset {
        match (&self.summer) {
            None => { return self.standard.clone(); },
            Some(summer) => {
                const year = DateTime.fromUnixSeconds(seconds + self.standard.seconds as i64).year;
                const start = summer.1.inYear(year) - self.standard.seconds as i64;
                const end = summer.2.inYear(year) - summer.0.seconds as i64;
                const isSummer = start < end ? seconds >= start && seconds < end : seconds >= start || seconds < end;
                return isSummer ? summer.0.clone() : self.standard.clone();
            },
        }
    }

    function parse(text: str): Rule | null {
        let parser = RuleParser { bytes: text.bytes(), text: text, at: 0 };
        const rule = parser.rule();
        return parser.at == text.length ? rule : null;
    }
}

struct RuleParser {
    text: str;
    bytes: []u8;
    at: usize;

    function peek(self: &RuleParser): u8 {
        return self.at < self.bytes.length ? self.bytes[self.at] : 0;
    }

    function take(self: &mut RuleParser, byte: u8): bool {
        if (self.peek() != byte) { return false; }
        self.at += 1;
        return true;
    }

    function rule(self: &mut RuleParser): Rule | null {
        const name = self.name()?;
        // The rules count to the west.
        const seconds = -self.time(24)?;
        const standard = ZoneOffset { seconds: seconds as i32, isDaylight: false, abbreviation: name };
        if (self.at == self.bytes.length) { return Rule { standard: standard, summer: null }; }
        const name = self.name()?;
        const ahead = self.peek() == ',' ? seconds + 3600 : -self.time(24)?;
        const summer = ZoneOffset { seconds: ahead as i32, isDaylight: true, abbreviation: name };
        if (!self.take(',')) { return null; }
        const start = self.turn()?;
        if (!self.take(',')) { return null; }
        const end = self.turn()?;
        return Rule { standard: standard, summer: Some((summer, start, end)) };
    }

    function name(self: &mut RuleParser): String | null {
        const isQuoted = self.take('<');
        const start = self.at;
        while (true) {
            const byte = self.peek();
            const isLetter = byte >= 'a' && byte <= 'z' || byte >= 'A' && byte <= 'Z';
            if (!isLetter && !(isQuoted && (byte == '+' || byte == '-' || byte >= '0' && byte <= '9'))) { break; }
            self.at += 1;
        }
        const name = self.text[start..self.at];
        if (name.length < 3 || isQuoted && !self.take('>')) { return null; }
        return String.from(name);
    }

    function digits(self: &mut RuleParser, limit: i64): i64 | null {
        const start = self.at;
        let value: i64 = 0;
        while (self.peek() >= '0' && self.peek() <= '9' && value <= limit) {
            value = value * 10 + (self.peek() - '0') as i64;
            self.at += 1;
        }
        return self.at == start || value > limit ? null : Some(value);
    }

    // Hours, and perhaps minutes and seconds.
    function time(self: &mut RuleParser, hours: i64): i64 | null {
        const isNegative = self.take('-');
        if (!isNegative) { const _ = self.take('+'); }
        let seconds = 3600 * self.digits(hours)?;
        if (self.take(':')) { seconds += 60 * self.digits(59)?; }
        if (self.take(':')) { seconds += self.digits(59)?; }
        return isNegative ? -seconds : seconds;
    }

    function turn(self: &mut RuleParser): Turn | null {
        let day = Day.Any(0);
        if (self.take('M')) {
            const month = self.digits(12)?;
            if (!self.take('.')) { return null; }
            const week = self.digits(5)?;
            if (!self.take('.')) { return null; }
            const weekday = self.digits(6)?;
            if (month == 0 || week == 0) { return null; }
            day = Day.Week(month as u32, week as u32, weekday as u32);
        } else if (self.take('J')) {
            const count = self.digits(365)?;
            if (count == 0) { return null; }
            day = Day.Common(count);
        } else {
            day = Day.Any(self.digits(365)?);
        }
        const time = self.take('/') ? self.time(167)? : 7200;
        return Turn { day: day, time: time };
    }
}
