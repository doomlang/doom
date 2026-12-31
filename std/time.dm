// Durations, clocks, and calendar dates in UTC.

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

    // Seconds since the Unix epoch.
    function unixSeconds(self: &DateTime): i64 {
        const days = daysFromCivil(self.year, self.month, self.day);
        return days * 86400 + (self.hour * 3600 + self.minute * 60 + self.second) as i64;
    }

    // Day of the week from 0 for Sunday to 6 for Saturday.
    function weekday(self: &DateTime): u32 {
        return floorMod(daysFromCivil(self.year, self.month, self.day) + 4, 7) as u32;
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

    function equals(self: &DateTime, other: &DateTime): bool {
        return self.compare(other) == 0;
    }

    function compare(self: &DateTime, other: &DateTime): i32 {
        const order = self.unixSeconds().compare(&other.unixSeconds());
        return order != 0 ? order : self.nanosecond.compare(&other.nanosecond);
    }

    // The form of dates in HTTP, such as "Sun, 06 Nov 1994 08:49:37 GMT".
    function toHttp(self: &DateTime): String {
        const days = "SunMonTueWedThuFriSat";
        const months = "JanFebMarAprMayJunJulAugSepOctNovDec";
        const (day, month) = (self.weekday() as usize * 3, (self.month - 1) as usize * 3);
        let out = String.from(days[day..day + 3]);
        out.push(", ");
        padded(self.day, 2, &mut out);
        out.push(` ${months[month..month + 3]} `);
        writeYear(self.year, &mut out);
        for (const (before, value) of [(" ", self.hour), (":", self.minute), (":", self.second)]) {
            out.push(*before);
            padded(*value, 2, &mut out);
        }
        out.push(" GMT");
        return out;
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
