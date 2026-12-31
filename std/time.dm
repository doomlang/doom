// Durations, clocks, and calendar dates in UTC.
import { utf8Width } from "./core/text.dm";

extern "C" {
    function doom_rt_time(monotonic: bool): i64;
    function doom_rt_sleep(nanoseconds: i64): void;
}

// A signed span of time with nanosecond precision, up to about 292 years.
export struct Duration implements Add, Display, Equal, Negate, Ordered, Scale<i64>, Subtract {
    readonly nanoseconds: i64;

    function fromNanoseconds(count: i64): Duration {
        return Duration { nanoseconds: count };
    }

    function fromMicroseconds(count: i64): Duration {
        return Duration { nanoseconds: count * 1000 };
    }

    function fromMilliseconds(count: i64): Duration {
        return Duration { nanoseconds: count * 1000000 };
    }

    function fromSeconds(count: i64): Duration {
        return Duration { nanoseconds: count * 1000000000 };
    }

    function milliseconds(self: Duration): i64 {
        return self.nanoseconds / 1000000;
    }

    function seconds(self: Duration): f64 {
        return self.nanoseconds as f64 / 1000000000.0;
    }

    // What the operators do.
    function add(self: &Duration, other: &Duration): Duration { return self.plus(*other); }
    function subtract(self: &Duration, other: &Duration): Duration { return self.minus(*other); }
    function scale(self: &Duration, factor: i64): Duration { return self.times(factor); }
    function negate(self: &Duration): Duration { return self.times(-1); }

    function plus(self: Duration, other: Duration): Duration {
        return Duration { nanoseconds: self.nanoseconds + other.nanoseconds };
    }

    function minus(self: Duration, other: Duration): Duration {
        return Duration { nanoseconds: self.nanoseconds - other.nanoseconds };
    }

    function times(self: Duration, factor: i64): Duration {
        return Duration { nanoseconds: self.nanoseconds * factor };
    }

    function equals(self: &Duration, other: &Duration): bool {
        return self.nanoseconds == other.nanoseconds;
    }

    function compare(self: &Duration, other: &Duration): i32 {
        return self.nanoseconds.compare(&other.nanoseconds);
    }

    // Such as "1.50s", "20.0ms", or "350ns".
    function format(self: &Duration, out: &mut String): void {
        const count = self.nanoseconds;
        const size = count as f64;
        if (count > -1000 && count < 1000) {
            out.push(`${count}ns`);
        } else if (count > -1000000 && count < 1000000) {
            out.push(`${(size / 1000.0).toFixed(1)}us`);
        } else if (count > -1000000000 && count < 1000000000) {
            out.push(`${(size / 1000000.0).toFixed(1)}ms`);
        } else {
            out.push(`${(size / 1000000000.0).toFixed(2)}s`);
        }
    }
}

// A point on a clock that never goes backwards, for measuring.
export struct Instant {
    private nanoseconds: i64;

    function now(): Instant {
        return Instant { nanoseconds: unsafe { doom_rt_time(true) } };
    }

    function elapsed(self: &Instant): Duration {
        return Instant.now().since(self);
    }

    function since(self: &Instant, earlier: &Instant): Duration {
        return Duration { nanoseconds: self.nanoseconds - earlier.nanoseconds };
    }
}

export function sleep(duration: Duration): void {
    unsafe { doom_rt_sleep(duration.nanoseconds); }
}

// Nanoseconds since 1970-01-01T00:00:00Z.
export function unixNanoseconds(): i64 {
    return unsafe { doom_rt_time(false) };
}

const DAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
const MONTHS = [
    "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
];

// A date and time in UTC in the Gregorian calendar.
export struct DateTime implements Display, Equal, Ordered {
    year: i32;
    // From 1 to 12.
    month: u32;
    // From 1 to 31.
    day: u32;
    hour: u32;
    minute: u32;
    second: u32;
    nanosecond: u32;

    function now(): DateTime {
        return DateTime.fromUnix(unixNanoseconds());
    }

    function fromUnix(nanoseconds: i64): DateTime {
        const second: i64 = 1000000000;
        const fraction = floorMod(nanoseconds, second);
        const total = (nanoseconds - fraction) / second;
        const inDay = floorMod(total, 86400);
        const (year, month, day) = civilDate((total - inDay) / 86400);
        return DateTime {
            year: year,
            month: month,
            day: day,
            hour: (inDay / 3600) as u32,
            minute: (inDay / 60 % 60) as u32,
            second: (inDay % 60) as u32,
            nanosecond: fraction as u32,
        };
    }

    function fromUnixSeconds(seconds: i64): DateTime {
        return DateTime.fromUnix(0).plusSeconds(seconds);
    }

    // The start of a day, or null when there is no such day.
    function fromDate(year: i32, month: u32, day: u32): DateTime | null {
        if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month)) { return null; }
        return DateTime { year, month, day, hour: 0, minute: 0, second: 0, nanosecond: 0 };
    }

    // Seconds since the Unix epoch.
    function unixSeconds(self: &DateTime): i64 {
        const days = daysFromCivil(self.year, self.month, self.day);
        return days * 86400 + (self.hour * 3600 + self.minute * 60 + self.second) as i64;
    }

    // Day of the week from 0 for Sunday to 6 for Saturday.
    function weekday(self: &DateTime): u32 {
        return floorMod(daysFromCivil(self.year, self.month, self.day) + 4, 7) as u32;
    }

    // Day of the year, from 1 for the first of January.
    function dayOfYear(self: &DateTime): u32 {
        return (daysFromCivil(self.year, self.month, self.day) - daysFromCivil(self.year, 1, 1)) as u32 + 1;
    }

    // Midnight at the start of the same day.
    function startOfDay(self: &DateTime): DateTime {
        return DateTime { year: self.year, month: self.month, day: self.day, hour: 0, minute: 0, second: 0, nanosecond: 0 };
    }

    // Parse "2024-05-01T12:30:00Z" with an optional fraction and offset.
    function parse(text: str): DateTime | null {
        if (text.length < 20 || text[4] != '-' || text[7] != '-' || text[13] != ':' || text[16] != ':') { return null; }
        if (text[10] != 'T' && text[10] != 't' && text[10] != ' ') { return null; }
        const year = digits(text, 0, 4);
        const month = digits(text, 5, 2);
        const day = digits(text, 8, 2);
        const hour = digits(text, 11, 2);
        const minute = digits(text, 14, 2);
        const second = digits(text, 17, 2);
        if (year == null || month == null || day == null || hour == null || minute == null || second == null) { return null; }
        if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year as i32, month)) { return null; }
        if (hour > 23 || minute > 59 || second > 59) { return null; }
        let at: usize = 19;
        let nanosecond: u32 = 0;
        if (text[at] == '.') {
            at += 1;
            let scale: u32 = 100000000;
            const start = at;
            while (at < text.length && text[at] >= '0' && text[at] <= '9') {
                nanosecond += (text[at] - '0') as u32 * scale;
                scale /= 10;
                at += 1;
            }
            if (at == start) { return null; }
        }
        let offset: i64 = 0;
        if (at >= text.length) { return null; }
        if (text[at] == 'Z' || text[at] == 'z') {
            at += 1;
        } else if (text[at] == '+' || text[at] == '-') {
            if (text.length != at + 6 || text[at + 3] != ':') { return null; }
            const hours = digits(text, at + 1, 2);
            const minutes = digits(text, at + 4, 2);
            if (hours == null || minutes == null || hours > 23 || minutes > 59) { return null; }
            offset = (hours * 3600 + minutes * 60) as i64;
            if (text[at] == '-') { offset = -offset; }
            at += 6;
        }
        if (at != text.length) { return null; }
        const local = DateTime { year: year as i32, month, day, hour, minute, second, nanosecond };
        const time = local.plusSeconds(-offset);
        // An offset can lead out of the years that this form can express.
        return time.year < 0 || time.year > 9999 ? null : Some(time);
    }

    function plusSeconds(self: &DateTime, seconds: i64): DateTime {
        const total = self.unixSeconds() + seconds;
        const inDay = floorMod(total, 86400);
        const (year, month, day) = civilDate((total - inDay) / 86400);
        return DateTime {
            year: year,
            month: month,
            day: day,
            hour: (inDay / 3600) as u32,
            minute: (inDay / 60 % 60) as u32,
            second: (inDay % 60) as u32,
            nanosecond: self.nanosecond,
        };
    }

    // The time after a duration, or before it when that is negative.
    function plus(self: &DateTime, duration: Duration): DateTime {
        const second: i64 = 1000000000;
        const fraction = floorMod(duration.nanoseconds, second);
        const total = self.nanosecond as i64 + fraction;
        let moved = self.plusSeconds((duration.nanoseconds - fraction) / second + total / second);
        moved.nanosecond = (total % second) as u32;
        return moved;
    }

    // The same day of a later month, or of an earlier one when the count is
    // negative. The 31st becomes the last day of a shorter month.
    function plusMonths(self: &DateTime, count: i32): DateTime {
        const months = self.year as i64 * 12 + self.month as i64 - 1 + count as i64;
        const month = floorMod(months, 12);
        let moved = *self;
        moved.year = ((months - month) / 12) as i32;
        moved.month = month as u32 + 1;
        moved.day = self.day.min(daysInMonth(moved.year, moved.month));
        return moved;
    }

    // How long ago an earlier time was, negative for a later one. Beyond 292
    // years, this is the longest duration.
    function since(self: &DateTime, earlier: &DateTime): Duration {
        const seconds = self.unixSeconds() - earlier.unixSeconds();
        const fraction = self.nanosecond as i64 - earlier.nanosecond as i64;
        return Duration.fromNanoseconds(seconds.saturatingMul(1000000000).saturatingAdd(fraction));
    }

    // Write the time in a form of its own, with the fields of `strftime`:
    //
    //     %Y 2024   %m 05   %d 01   %H 14   %M 30   %S 09   %f 250000 (microseconds)
    //     %y 24     %b May  %B May  %a Wed  %A Wednesday
    //     %I 02     %p PM   %j 122  %F is %Y-%m-%d   %T is %H:%M:%S   %% is a percent sign
    //
    // Names are English. Another letter after a percent sign is a mistake in
    // the program, and panics.
    @caller function toText(self: &DateTime, pattern: str): String {
        let out = String.new();
        let rest = pattern;
        while (rest.splitOnce("%") is Some((before, after))) {
            out.push(before);
            if (after.isEmpty()) { panic("the pattern of a time ends with '%'"); }
            match (after[0]) {
                'Y' => writeYear(self.year, &mut out),
                'y' => padded(floorMod(self.year as i64, 100) as u32, 2, &mut out),
                'm' => padded(self.month, 2, &mut out),
                'd' => padded(self.day, 2, &mut out),
                'H' => padded(self.hour, 2, &mut out),
                'I' => padded((self.hour + 11) % 12 + 1, 2, &mut out),
                'M' => padded(self.minute, 2, &mut out),
                'S' => padded(self.second, 2, &mut out),
                'f' => padded(self.nanosecond / 1000, 6, &mut out),
                'j' => padded(self.dayOfYear(), 3, &mut out),
                'p' => out.push(self.hour < 12 ? "AM" : "PM"),
                'b' => out.push(MONTHS[self.month as usize - 1][..3]),
                'B' => out.push(MONTHS[self.month as usize - 1]),
                'a' => out.push(DAYS[self.weekday() as usize][..3]),
                'A' => out.push(DAYS[self.weekday() as usize]),
                'F' => out.push(&self.toText("%Y-%m-%d")),
                'T' => out.push(&self.toText("%H:%M:%S")),
                '%' => out.push("%"),
                _ => panic(&`the pattern '${pattern}' has a field that is unknown`),
            }
            rest = after[1..];
        }
        out.push(rest);
        return out;
    }

    // Read a time in a form of its own, with the fields that `toText` writes
    // except %j, %a, and %A. Upper and lower case of names are the same, and
    // fields that are missing in the pattern are those of 1970-01-01.
    //
    //     DateTime.parseText("01/May/2024:14:30:09", "%d/%b/%Y:%H:%M:%S")
    @caller function parseText(text: str, pattern: str): DateTime | null {
        let time = DateTime { year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0, nanosecond: 0 };
        let isAfternoon: bool | null = null;
        const full = pattern.replace("%F", "%Y-%m-%d").replace("%T", "%H:%M:%S");
        let form = full.asStr();
        let rest = text;
        while (!form.isEmpty()) {
            if (form[0] != '%') {
                if (rest.isEmpty() || rest[0] != form[0]) { return null; }
                // Both are the same character, also if it has several bytes.
                const width = utf8Width(form.bytes(), 0);
                rest = rest.stripPrefix(form[..width]) ?? return null;
                form = form[width..];
                continue;
            }
            if (form.length < 2) { panic("the pattern of a time ends with '%'"); }
            const field = form[1];
            form = form[2..];
            const width: usize = match (field) { 'Y' => 4, 'f' => 6, 'm' | 'd' | 'H' | 'I' | 'M' | 'S' | 'y' => 2, _ => 0 };
            if (width > 0) {
                if (rest.length < width) { return null; }
                const value = digits(rest, 0, width) ?? return null;
                rest = rest[width..];
                match (field) {
                    'Y' => { time.year = value as i32; },
                    // As in C, 69 to 99 belong to the last century.
                    'y' => { time.year = value as i32 + (value < 69 ? 2000 : 1900); },
                    'm' => { time.month = value; },
                    'd' => { time.day = value; },
                    'H' => { time.hour = value; },
                    'I' => {
                        if (value < 1 || value > 12) { return null; }
                        time.hour = value % 12;
                    },
                    'M' => { time.minute = value; },
                    'S' => { time.second = value; },
                    _ => { time.nanosecond = value * 1000; },
                }
                continue;
            }
            match (field) {
                'b' | 'B' => {
                    const found = MONTHS.iterate().findIndex((name) => startsWithName(rest, field == 'b' ? name[..3] : *name));
                    const index = found ?? return null;
                    time.month = index as u32 + 1;
                    rest = rest[(field == 'b' ? 3 : MONTHS[index].length)..];
                },
                'p' => {
                    if (rest.length < 2) { return null; }
                    const half = rest.bytes()[..2];
                    isAfternoon = match (half) { ['A' | 'a', 'M' | 'm'] => false, ['P' | 'p', 'M' | 'm'] => true, _ => return null };
                    rest = rest[2..];
                },
                '%' => { rest = rest.stripPrefix("%") ?? return null; },
                _ => { panic(&`the pattern '${pattern}' has a field that cannot be read`); },
            }
        }
        if (isAfternoon == true && time.hour < 12) { time.hour += 12; }
        const isDay = DateTime.fromDate(time.year, time.month, time.day).isSome();
        return rest.isEmpty() && isDay && time.hour < 24 && time.minute < 60 && time.second < 60 ? Some(time) : null;
    }

    function equals(self: &DateTime, other: &DateTime): bool {
        return self.compare(other) == 0;
    }

    function compare(self: &DateTime, other: &DateTime): i32 {
        const order = self.unixSeconds().compare(&other.unixSeconds());
        return order != 0 ? order : self.nanosecond.compare(&other.nanosecond);
    }

    // The form of dates in HTTP, such as "Sun, 06 Nov 1994 08:49:37 GMT".
    function toHttp(self: &DateTime): String {
        return self.toText("%a, %d %b %Y %T GMT");
    }

    // RFC 3339, with milliseconds when there is a fraction.
    function format(self: &DateTime, out: &mut String): void {
        writeYear(self.year, out);
        out.push("-");
        padded(self.month, 2, out);
        out.push("-");
        padded(self.day, 2, out);
        out.push("T");
        padded(self.hour, 2, out);
        out.push(":");
        padded(self.minute, 2, out);
        out.push(":");
        padded(self.second, 2, out);
        if (self.nanosecond != 0) {
            out.push(".");
            padded(self.nanosecond / 1000000, 3, out);
        }
        out.push("Z");
    }
}

export function isLeapYear(year: i32): bool {
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
}

export function daysInMonth(year: i32, month: u32): u32 {
    return match (month) {
        2 => isLeapYear(year) ? 29 : 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    };
}

function floorMod(value: i64, by: i64): i64 {
    const rest = value % by;
    return rest < 0 ? rest + by : rest;
}

function digits(text: str, start: usize, count: usize): u32 | null {
    let value: u32 = 0;
    for (const i of start..start + count) {
        if (text[i] < '0' || text[i] > '9') { return null; }
        value = value * 10 + (text[i] - '0') as u32;
    }
    return value;
}

// Whether a text starts with a name, in small or capital letters.
function startsWithName(text: str, name: str): bool {
    return text.length >= name.length && (0..name.length).every((i) => (text[i] | 32) == (name[i] | 32));
}

function writeYear(year: i32, out: &mut String): void {
    if (year < 0) { out.push("-"); }
    padded((year < 0 ? -year : year) as u32, 4, out);
}

function padded(value: u32, width: usize, out: &mut String): void {
    const text = `${value}`;
    for (const _ of text.length..width.max(text.length)) { out.push("0"); }
    out.push(&text);
}

// Days since the epoch, counting years from March so that leap days come
// last. An era is 400 years.
function daysFromCivil(year: i32, month: u32, day: u32): i64 {
    const y = year as i64 - (month <= 2 ? 1 : 0);
    const yearOfEra = floorMod(y, 400);
    const era = (y - yearOfEra) / 400;
    const m = month as i64;
    const dayOfYear = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + day as i64 - 1;
    const dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear;
    return era * 146097 + dayOfEra - 719468;
}

function civilDate(days: i64): (i32, u32, u32) {
    const shifted = days + 719468;
    const dayOfEra = floorMod(shifted, 146097);
    const era = (shifted - dayOfEra) / 146097;
    const yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146096) / 365;
    const dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100);
    const part = (5 * dayOfYear + 2) / 153;
    const day = dayOfYear - (153 * part + 2) / 5 + 1;
    const month = part < 10 ? part + 3 : part - 9;
    const year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0);
    return (year as i32, month as u32, day as u32);
}
