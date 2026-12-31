#!/usr/bin/env python3
"""Write std/core/unicode.dm from the files of the Unicode Character Database.

    python3 tools/unicode.py DIRECTORY > std/core/unicode.dm

DIRECTORY holds UnicodeData.txt, SpecialCasing.txt, CaseFolding.txt,
EastAsianWidth.txt, DerivedCoreProperties.txt, CompositionExclusions.txt,
GraphemeBreakProperty.txt, and emoji-data.txt of one version, from
https://www.unicode.org/Public/VERSION/ucd/.
"""
import os
import sys

root = sys.argv[1]


def rows(name):
    for line in open(os.path.join(root, name), encoding="utf-8"):
        line = line.split("#")[0].strip()
        if line:
            yield [part.strip() for part in line.split(";")]


def span(text):
    parts = [int(part, 16) for part in text.split("..")]
    return parts[0], parts[-1]


version = open(os.path.join(root, "SpecialCasing.txt")).readline().split("-")[1].rsplit(".", 1)[0]
category, combining, parts, upper, lower = {}, {}, {}, {}, {}
first = None
for row in rows("UnicodeData.txt"):
    code = int(row[0], 16)
    if row[1].endswith("First>"):
        first = code
        continue
    for each in range(first if first is not None else code, code + 1):
        category[each] = row[2]
    first = None
    if row[3] != "0":
        combining[code] = int(row[3])
    if row[5] and not row[5].startswith("<"):
        parts[code] = [int(part, 16) for part in row[5].split()]
    if row[12]:
        upper[code] = int(row[12], 16)
    if row[13]:
        lower[code] = int(row[13], 16)

special_upper, special_lower = {}, {}
for row in rows("SpecialCasing.txt"):
    if len(row) > 5 and row[4]:
        continue
    code = int(row[0], 16)
    big, small = [int(x, 16) for x in row[3].split()], [int(x, 16) for x in row[1].split()]
    if big != [upper.get(code, code)]:
        special_upper[code] = big
    if small != [lower.get(code, code)]:
        special_lower[code] = small

fold = {}
for row in rows("CaseFolding.txt"):
    if row[1] in "CF":
        fold[int(row[0], 16)] = [int(x, 16) for x in row[2].split()]
# Only what differs from the lower case.
special_fold = {}
for code in set(fold) | set(lower):
    plain = [lower.get(code, code)]
    if fold.get(code, [code]) != plain:
        special_fold[code] = fold.get(code, [code])

props = {}
incb = {}
for row in rows("DerivedCoreProperties.txt"):
    a, b = span(row[0])
    for code in range(a, b + 1):
        if row[1] == "InCB":
            incb[code] = {"Consonant": 1, "Linker": 2, "Extend": 3}[row[2]]
        else:
            props.setdefault(row[1], set()).add(code)

BREAKS = {"CR": 1, "LF": 2, "Control": 3, "Extend": 4, "ZWJ": 5, "Regional_Indicator": 6,
          "Prepend": 7, "SpacingMark": 8, "L": 9, "V": 10, "T": 11}
breaks = {}
for row in rows("GraphemeBreakProperty.txt"):
    if row[1] in BREAKS:
        a, b = span(row[0])
        for code in range(a, b + 1):
            breaks[code] = BREAKS[row[1]]
for code, kind in incb.items():
    breaks[code] = breaks.get(code, 0) | kind << 4
for row in rows("emoji-data.txt"):
    if row[1] == "Extended_Pictographic":
        a, b = span(row[0])
        for code in range(a, b + 1):
            breaks[code] = breaks.get(code, 0) | 64

width = {}
for row in rows("EastAsianWidth.txt"):
    if row[1] in "WF":
        a, b = span(row[0])
        for code in range(a, b + 1):
            width[code] = 2
for code, kind in category.items():
    if kind in ("Mn", "Me", "Cf") and code != 0xAD or 0x1160 <= code <= 0x11FF:
        width[code] = 0

KINDS = {"L": 1, "M": 2, "N": 3, "P": 4, "S": 5}
kinds = {code: KINDS[kind[0]] for code, kind in category.items() if kind[0] in KINDS}

excluded = {code for row in rows("CompositionExclusions.txt") for code in range(span(row[0])[0], span(row[0])[1] + 1)}
pairs = []
for code, items in parts.items():
    if len(items) == 2 and code not in excluded and code not in combining and items[0] not in combining:
        pairs.append((items[0], items[1], code))


def ranges(values):
    """(start, end, value) for neighbours with one value."""
    out = []
    for code in sorted(values):
        if out and out[-1][1] + 1 == code and out[-1][2] == values[code]:
            out[-1][1] = code
        else:
            out.append([code, code, values[code]])
    return out


def strides(values):
    """(start, end, step, value), where neighbours may leave out every second one."""
    out = []
    for code in sorted(values):
        last = out[-1] if out else None
        step = code - last[1] if last else 0
        if last and last[3] == values[code] and step in (1, 2) and (last[0] == last[1] or last[2] == step):
            last[1], last[2] = code, step
        else:
            out.append([code, code, 1, values[code]])
    return out


def table(name, kind, items, comment):
    print(f"\n// {comment}")
    print(f"export const {name}: [{kind}; {len(items)}] = [")
    line = "   "
    for item in items:
        text = "(" + ", ".join(item if isinstance(item, str) else str(item) for item in item) + "),"
        if len(line) + len(text) > 118:
            print(line)
            line = "   "
        line += " " + text
    print(line)
    print("];")


def text(codes):
    return '"' + "".join("\\u{%x}" % code for code in codes) + '"'


print(f"""// Tables of Unicode {version} for std/unicode, written by tools/unicode.py.
//
// The data comes from the Unicode Character Database, copyright 1991-2025
// Unicode, Inc., under the Unicode License V3: https://www.unicode.org/license.txt""")
table("UPPER", "(u32, u32, u32, i32)", strides({c: t - c for c, t in upper.items()}), "First, last, step, and the way to the upper case.")
table("LOWER", "(u32, u32, u32, i32)", strides({c: t - c for c, t in lower.items()}), "First, last, step, and the way to the lower case.")
table("SPECIAL_UPPER", "(u32, str)", [(c, text(t)) for c, t in sorted(special_upper.items())], "Characters with several others as their upper case.")
table("SPECIAL_LOWER", "(u32, str)", [(c, text(t)) for c, t in sorted(special_lower.items())], "The same for the lower case.")
table("SPECIAL_FOLD", "(u32, str)", [(c, text(t)) for c, t in sorted(special_fold.items())], "Characters that compare as something other than their lower case.")
table("IS_UPPER", "(u32, u32, u32, i32)", strides({c: 0 for c in props["Uppercase"]}), "First, last, and step of upper case letters.")
table("IS_LOWER", "(u32, u32, u32, i32)", strides({c: 0 for c in props["Lowercase"]}), "First, last, and step of lower case letters.")
table("KINDS", "(u32, u32, u32)", ranges(kinds), "First, last, and 1 for letters, 2 marks, 3 numbers, 4 punctuation, 5 symbols.")
table("WIDTHS", "(u32, u32, u32)", ranges(width), "First, last, and the columns in a terminal, unless it is 1.")
table("BREAKS", "(u32, u32, u32)", ranges(breaks), "First, last, and the class for the rules about grapheme clusters: the class in\n// 4 bits, the part of a conjunct in 2, and one for pictures.")
table("COMBINING", "(u32, u32, u32)", ranges(combining), "First, last, and combining class.")
table("PARTS", "(u32, u32, u32)", [(c, *(t + [0])[:2]) for c, t in sorted(parts.items())], "Characters with their one or two canonical parts.")
table("PAIRS", "(u32, u32, u32)", sorted(pairs), "Two parts and the character that they form.")
