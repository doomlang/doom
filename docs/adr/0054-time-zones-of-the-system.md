# 0054 Read the time zones of the system

## Decision

`std/timezone` reads the TZif files that Linux and macOS keep, including the
rule for the years after the last entry, and asks ICU on Windows. The library
contains no zones of its own. Programs can also build a zone from the bytes of
such a file.

A local time that a clock shows twice or never is not an error. `resolve`
takes the earlier one, and `isAmbiguous` tells.

## Reasons

- Rules change several times a year, and the system gets those updates.
- The data would add 400 KB to programs.

## Consequences

Small containers without the package `tzdata` only know UTC and fixed offsets.
`TimeZone.load` reports that.
