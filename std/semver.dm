// Semantic versions and requirements, following semver.org 2.0.0.
export struct Version implements Display, Equal, Ordered {
    major: u64;
    minor: u64;
    patch: u64;
    // Text after `-` and `+`, or empty.
    prerelease: String;
    build: String;

    function parse(text: str): Version | null {
        let rest = text;
        let build = "";
        const plus = rest.indexOf("+");
        if (plus != null) {
            build = rest[plus + 1..];
            rest = rest[..plus];
            if (!validParts(build, false)) { return null; }
        }
        let prerelease = "";
        const dash = rest.indexOf("-");
        if (dash != null) {
            prerelease = rest[dash + 1..];
            rest = rest[..dash];
            if (!validParts(prerelease, true)) { return null; }
        }
        const parts = rest.split(".").collect();
        if (parts.length != 3) { return null; }
        const major = component(parts[0]);
        const minor = component(parts[1]);
        const patch = component(parts[2]);
        if (major == null || minor == null || patch == null) { return null; }
        return Version { major, minor, patch, prerelease: String.from(prerelease), build: String.from(build) };
    }

    function clone(self: &Version): Version {
        return Version {
            major: self.major,
            minor: self.minor,
            patch: self.patch,
            prerelease: self.prerelease.clone(),
            build: self.build.clone(),
        };
    }

    function format(self: &Version, out: &mut String): void {
        out.push(`${self.major}.${self.minor}.${self.patch}`);
        if (!self.prerelease.isEmpty()) { out.push(`-${self.prerelease}`); }
        if (!self.build.isEmpty()) { out.push(`+${self.build}`); }
    }

    function equals(self: &Version, other: &Version): bool {
        return self.compare(other) == 0;
    }

    // Build metadata does not affect precedence.
    function compare(self: &Version, other: &Version): i32 {
        if (self.major != other.major) { return self.major.compare(&other.major); }
        if (self.minor != other.minor) { return self.minor.compare(&other.minor); }
        if (self.patch != other.patch) { return self.patch.compare(&other.patch); }
        if (self.prerelease.isEmpty() || other.prerelease.isEmpty()) {
            return (self.prerelease.isEmpty() ? 1 : 0) - (other.prerelease.isEmpty() ? 1 : 0);
        }
        const left = self.prerelease.split(".").collect();
        const right = other.prerelease.split(".").collect();
        for (const i of 0..left.length.min(right.length)) {
            const (a, b) = (left[i].parseU64(), right[i].parseU64());
            const order = a != null && b != null ? a.compare(&b) : a != null ? -1 : b != null ? 1 : left[i].compare(&right[i]);
            if (order != 0) { return order; }
        }
        return left.length.compare(&right.length);
    }
}

function component(text: str): u64 | null {
    if (text.length > 1 && text[0] == '0') { return null; }
    return text.parseU64();
}

function validParts(text: str, strict: bool): bool {
    for (const part of text.split(".")) {
        if (part.length == 0) { return false; }
        let numeric = true;
        for (const byte of part.bytes()) {
            const digit = *byte >= '0' && *byte <= '9';
            const letter = *byte >= 'a' && *byte <= 'z' || *byte >= 'A' && *byte <= 'Z' || *byte == '-';
            if (!digit && !letter) { return false; }
            if (!digit) { numeric = false; }
        }
        if (strict && numeric && part.length > 1 && part[0] == '0') { return false; }
    }
    return true;
}

// Versions from `low` up to, but not including, `high`.
struct Bounds {
    low: Version;
    high: Version | null;
}

// Accepted versions such as "^1.2.0", "~1.2", ">=1.0.0 <2.0.0", "1.2.3",
// or "*". A plain version means the same as with `^`.
export struct Requirement implements Display {
    private text: String;
    private bounds: Vector<Bounds>;

    function parse(text: str): Requirement | null {
        let bounds = Vector<Bounds>.new();
        for (const part of text.split(" ")) {
            if (part.length == 0) { continue; }
            const parsed = parseBounds(part);
            if (parsed == null) { return null; }
            bounds.push(parsed!);
        }
        if (bounds.length == 0) { return null; }
        return Requirement { text: String.from(text.trim()), bounds: bounds };
    }

    // Prereleases only match when a bound names the same release.
    function accepts(self: &Requirement, version: &Version): bool {
        let named = version.prerelease.isEmpty();
        for (const bound of &self.bounds) {
            if (*version < bound.low) { return false; }
            match (&bound.high) {
                Some(high) => { if (!(*version < *high)) { return false; } },
                None => {},
            }
            const low = &bound.low;
            const same = low.major == version.major && low.minor == version.minor && low.patch == version.patch;
            if (same && !low.prerelease.isEmpty()) { named = true; }
        }
        return named;
    }

    function format(self: &Requirement, out: &mut String): void {
        out.push(&self.text);
    }
}

function release(major: u64, minor: u64, patch: u64): Version {
    return Version { major, minor, patch, prerelease: String.new(), build: String.new() };
}

// The first version after every prerelease and build of a version.
function after(version: &Version): Version {
    if (version.prerelease.isEmpty()) { 
        let next = release(version.major, version.minor, version.patch + 1);
        next.prerelease.push("0");
        return next;
    }
    let next = version.clone();
    next.prerelease.push(".0");
    return next;
}

function parseBounds(text: str): Bounds | null {
    if (text == "*") { return Bounds { low: release(0, 0, 0), high: null }; }
    let operator = "^";
    let rest = text;
    for (const candidate of [">=", "<=", ">", "<", "=", "^", "~"]) {
        const inner = text.stripPrefix(*candidate);
        if (inner == null) { continue; }
        operator = *candidate;
        rest = inner;
        break;
    }
    // Missing parts count as zero but widen the accepted range.
    const suffix = (rest.indexOf("-") ?? rest.length).min(rest.indexOf("+") ?? rest.length);
    const count = rest[..suffix].split(".").collect().length;
    const parsed = Version.parse(&(count == 1 ? `${rest}.0.0` : count == 2 ? `${rest}.0` : String.from(rest)));
    if (parsed == null) { return null; }
    const low = parsed!;
    const (major, minor, patch) = (low.major, low.minor, low.patch);
    return match (operator) {
        ">=" => Bounds { low: low, high: null },
        ">" => Bounds { low: after(&low), high: null },
        "<" => Bounds { low: release(0, 0, 0), high: low },
        "<=" => Bounds { low: release(0, 0, 0), high: after(&low) },
        "=" => {
            const high = after(&low);
            Bounds { low: low, high: high }
        },
        "~" => Bounds { low: low, high: count == 1 ? release(major + 1, 0, 0) : release(major, minor + 1, 0) },
        _ => {
            const high = major > 0 || count == 1 ? release(major + 1, 0, 0)
                : minor > 0 || count == 2 ? release(0, minor + 1, 0) : release(0, 0, patch + 1);
            Bounds { low: low, high: high }
        },
    };
}
