import { IoError, System, system } from "std/os";
import { DateTime } from "std/time";
import { TimeZone } from "std/timezone";

function show(zone: &TimeZone, time: str): String {
    return zone.at(&DateTime.parse(time)!).toString();
}

function resolved(zone: &TimeZone, local: str): String {
    return zone.resolve(&DateTime.parse(`${local}Z`)!).toString();
}

test "zones that never change" {
    assert(show(&TimeZone.utc(), "2024-05-01T12:30:00Z") == "2024-05-01T12:30:00+00:00");
    const zone = TimeZone.fixed(-12600);
    assert(zone.name == "-03:30");
    assert(show(&zone, "2024-01-01T01:00:00.250Z") == "2023-12-31T21:30:00.250-03:30");
    assert(resolved(&zone, "2023-12-31T21:30:00") == "2023-12-31T21:30:00-03:30");
}

test "rules in the north" {
    const zone = TimeZone.fromRule("CET-1CEST,M3.5.0,M10.5.0/3")!;
    assert(show(&zone, "2024-03-31T00:59:59Z") == "2024-03-31T01:59:59+01:00");
    assert(show(&zone, "2024-03-31T01:00:00Z") == "2024-03-31T03:00:00+02:00");
    assert(show(&zone, "2024-10-27T00:59:59Z") == "2024-10-27T02:59:59+02:00");
    assert(show(&zone, "2024-10-27T01:00:00Z") == "2024-10-27T02:00:00+01:00");
    const summer = zone.offsetAt(&DateTime.parse("2500-07-01T00:00:00Z")!);
    assert(summer.abbreviation == "CEST");
    assert(summer.isDaylight);
    assert(summer.seconds == 7200);
}

test "local times that are skipped or happen twice" {
    const zone = TimeZone.fromRule("CET-1CEST,M3.5.0,M10.5.0/3")!;
    assert(resolved(&zone, "2024-07-01T12:00:00") == "2024-07-01T12:00:00+02:00");
    assert(resolved(&zone, "2024-03-31T02:30:00") == "2024-03-31T03:30:00+02:00");
    assert(resolved(&zone, "2024-03-31T03:00:00") == "2024-03-31T03:00:00+02:00");
    assert(resolved(&zone, "2024-10-27T02:30:00") == "2024-10-27T02:30:00+02:00");
    assert(resolved(&zone, "2024-10-27T03:00:00") == "2024-10-27T03:00:00+01:00");
    assert(zone.isAmbiguous(&DateTime.parse("2024-03-31T02:30:00Z")!));
    assert(zone.isAmbiguous(&DateTime.parse("2024-10-27T02:30:00Z")!));
    for (const time of ["2024-03-31T01:59:59Z", "2024-03-31T03:00:00Z", "2024-10-27T03:00:00Z", "2024-10-27T01:59:59Z"]) {
        assert(!zone.isAmbiguous(&DateTime.parse(*time)!), *time);
    }
}

test "rules in the south and unusual ones" {
    const south = TimeZone.fromRule("AEST-10AEDT,M10.1.0,M4.1.0/3")!;
    assert(show(&south, "2024-01-01T00:00:00Z") == "2024-01-01T11:00:00+11:00");
    assert(show(&south, "2024-07-01T00:00:00Z") == "2024-07-01T10:00:00+10:00");
    assert(show(&south, "2024-12-31T23:59:59Z") == "2025-01-01T10:59:59+11:00");
    // Winter time counts as an exception here, and a change is a day early.
    const nuuk = TimeZone.fromRule("<-02>2<-01>,M3.5.0/-1,M10.5.0/0")!;
    assert(show(&nuuk, "2024-03-31T00:59:59Z") == "2024-03-30T22:59:59-02:00");
    assert(show(&nuuk, "2024-03-31T01:00:00Z") == "2024-03-31T00:00:00-01:00");
    const days = TimeZone.fromRule("AAA0BBB,J60,300/1:30:15")!;
    assert(show(&days, "2024-03-01T01:59:59Z") == "2024-03-01T01:59:59+00:00");
    assert(show(&days, "2024-03-01T02:00:00Z") == "2024-03-01T03:00:00+01:00");
    for (const text of ["", "CE-1", "CET", "CET-25", "CET-1CEST", "CET-1CEST,M13.1.0,M1.1.0", "CET-1CEST,M3.0.0,M1.1.0", "CET-1x", "<CET-1", "CET-1CEST,J0,J5"]) {
        assert(TimeZone.fromRule(*text).isNone(), *text);
    }
}

test "damaged files of the database" {
    assert(TimeZone.fromBytes("a", []).isNone());
    let bytes = Vector<u8>.new();
    bytes.append("TZif2".bytes());
    bytes.resize(44, 0);
    assert(TimeZone.fromBytes("a", &bytes).isNone());
    bytes[39] = 255;
    assert(TimeZone.fromBytes("a", &bytes).isNone());
    for (const i of 20..44) { bytes[i] = 255; }
    assert(TimeZone.fromBytes("a", &bytes).isNone());
}

test "zones of the system" {
    const zone = match (TimeZone.load("America/New_York")) {
        Ok(zone) => zone,
        // Small systems have no zones.
        Err(error) => { assert(error == IoError.NotFound || error == IoError.Unsupported); return; },
    };
    assert(show(&zone, "2024-07-04T12:00:00Z") == "2024-07-04T08:00:00-04:00");
    assert(show(&zone, "2040-01-04T12:00:00Z") == "2040-01-04T07:00:00-05:00");
    // The rules of 1974 were different.
    assert(show(&zone, "1974-02-01T12:00:00Z") == "1974-02-01T08:00:00-04:00");
    if (system() != System.Windows) { assert(zone.offsetAt(&DateTime.parse("2024-07-04T12:00:00Z")!).abbreviation == "EDT"); }
    for (const name of ["", "Nowhere/Land", "../etc/passwd", "/etc/localtime", "Europe/", "Europe/.x"]) {
        assert(TimeZone.load(*name).isErr(), *name);
    }
    assert(TimeZone.local().isOk());
}
