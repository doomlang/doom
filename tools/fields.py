"""Compares work with fields between debug builds and the optimizer.

    python3 tools/fields.py [SEED] [SECONDS]

Writes random functions that do the same with fields of structs that are next to
each other. The optimizer puts two of them into one vector and the code into a new
order, so the results have to stay the same, also when two references lead to one
struct or something between two writes reads it. Programs that differ remain in
target/fields. DOOM_TEST_RUNNER starts the programs, and DOOM_TEST_FLAGS adds
flags like --target.
"""

import os
import random
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

SEED = int(sys.argv[1]) if len(sys.argv) > 1 else int(time.time())
END = time.time() + (float(sys.argv[2]) if len(sys.argv) > 2 else 50)
WORKERS = max(1, (os.cpu_count() or 2) // 2)
DOOM = os.path.abspath(os.environ.get("DOOM_TEST_BINARY", "build/doom"))
os.environ["DOOM_STRICT"] = "1"
FLAGS = os.environ.get("DOOM_TEST_FLAGS", "").split()
RUNNER = os.environ.get("DOOM_TEST_RUNNER", "")
OUT = f"target/fields/{SEED}"
os.makedirs(OUT, exist_ok=True)
FUNCTIONS = 8


class Function:
    """Statements that mostly repeat themselves for every field."""

    def __init__(self, pick, number, kind, fields):
        self.pick, self.number, self.kind, self.fields = pick, number, kind, fields
        self.groups, self.count = [], 0

    def whole(self):
        return self.pick.choice(["*a", "*b", "items[i]", "items[j]", "items[i]"])

    def place(self, field):
        """Something that has a value for each field."""
        pick = self.pick
        if self.groups and pick.random() < 0.55:
            name, known = pick.choice(self.groups)
            return lambda f: f"{name}{f}" if f in known else f"(k + {len(f)}.5)"
        whole = pick.choice(["a", "b", "items[i]", "items[j]"])
        turn = pick.choice([0, 0, 0, 0, 1])
        return lambda f: f"{whole}.{self.fields[(self.fields.index(f) + turn) % len(self.fields)]}"

    def expression(self, depth=0):
        pick = self.pick
        if depth > 2 or pick.random() < 0.3:
            return pick.choice([self.place(None), self.place(None), self.place(None), lambda f: "k", lambda f: "s", lambda f: "h"])
        left, right, op = self.expression(depth + 1), self.expression(depth + 1), pick.choice("+-**+-/")
        if pick.random() < 0.08:
            # One of the fields is different.
            odd = pick.choice(self.fields)
            return lambda f: f"({right(f)} {op} {left(f)})" if f == odd else f"({left(f)} {op} {right(f)})"
        if pick.random() < 0.06:
            return lambda f: f"({left(f)} < {right(f)} ? {left(f)} : {right(f)})"
        return lambda f: f"({left(f)} {op} {right(f)})"

    def some(self):
        pick = self.pick
        first = pick.randint(0, max(0, len(self.fields) - 2))
        out = self.fields[first:first + pick.choice([2, 2, 3, 4])]
        if pick.random() < 0.15:
            out = out[::-1]
        return out

    def statement(self, depth=0):
        pick, kind, fields, each = self.pick, self.pick.random(), self.some(), self.expression()
        if kind < 0.3 and depth == 0:
            name = f"v{self.count}"
            self.count += 1
            if pick.random() < 0.4:
                each = self.place(None)
            lines = [f"const {name}{f} = {each(f)};" for f in fields]
            if pick.random() < 0.5:
                # Something between two reads writes to one of these places.
                lines.insert(pick.randint(1, len(lines)), f"{pick.choice(['a', 'items[i]', 'items[j]'])}.{pick.choice(fields)} = {pick.choice(['s', 'k', 's + k'])};")
            self.groups.append((name, fields))
            return " ".join(lines)
        if kind < 0.72:
            whole, op = pick.choice(["a", "a", "items[i]", "items[j]"]), pick.choice(["=", "=", "+=", "-=", "*="])
            lines = [f"{whole}.{f} {op} {each(f)};" for f in fields]
            if pick.random() < 0.4:
                lines.insert(pick.randint(0, len(lines)), pick.choice([f"s += {self.place(None)(pick.choice(self.fields))};", "note(out, s);", f"items[j].{pick.choice(self.fields)} = s;"]))
            return " ".join(lines)
        if kind < 0.9:
            one, two = self.place(None), self.place(None)
            return "s " + pick.choice(["=", "+=", "-="]) + " " + " + ".join(f"{one(f)} * {pick.choice([one, two])(f)}" for f in fields) + ";"
        if depth == 0:
            inside = " ".join(self.statement(1) for _ in range(pick.randint(1, 2)))
            return pick.choice([f"if (s < k) {{ {inside} }}", f"for (const _ of 0..n) {{ {inside} }}", f"for (const _ of 0..3) {{ {inside} }}"])
        return "note(out, s);"

    def text(self):
        body = "\n    ".join(self.statement() for _ in range(self.pick.randint(2, 6)))
        kept = " + ".join([f"{name}{f}" for name, known in self.groups for f in known][:4] or ["k"])
        return (f"function f{self.number}(a: &mut P, b: &P, items: []mut P, i: usize, j: usize, k: {self.kind}, n: usize, out: &mut Vector<{self.kind}>): {self.kind} {{\n"
                f"    let s: {self.kind} = k;\n    const h: {self.kind} = 0.5;\n    {body}\n    return s + {kept};\n}}\n")


def program(pick):
    kind = pick.choice(["f64", "f64", "f32"])
    names = ["x", "y", "z", "w", "u", "v"][:pick.randint(2, 6)]
    fields = [f"{name}: {kind};" for name in names]
    if pick.random() < 0.3:
        fields.insert(pick.randint(0, len(fields)), "tag: u32;")
    number = lambda: pick.choice(["0.0", "1.0", "-1.5", "0.25", "3.0", "-7.0", "1000.0", "0.1"])
    make = lambda: "P { " + ", ".join(f"{name}: {number()}" for name in names) + (", tag: 7" if len(fields) > len(names) else "") + " }"
    functions = "".join(Function(pick, n, kind, names).text() for n in range(FUNCTIONS))
    show = lambda item: "`" + " ".join(f"${{{item}.{name}}}" for name in names) + "`"
    calls = ""
    for n in range(FUNCTIONS):
        for _ in range(3):
            i, j = pick.randint(0, 3), pick.choice([0, 1, 2, 3, 3, 4])
            j = i if pick.random() < 0.5 else j
            guard = f"if ({j} < items.length) " if j == 4 else ""
            calls += (f"    {guard}{{ let p = {make()}; const q = {make()}; println(f{n}(&mut p, &q, &mut items, {i}, {j}, {number()}, {pick.randint(0, 3)}, &mut out)); println({show('p')}); }}\n"
                      f"    for (const item of &items) {{ println({show('item')}); }}\n")
        calls += f"    items = [{', '.join(make() for _ in range(4))}];\n"
    return (f"struct P {{ {' '.join(fields)} }}\n"
            f"function note(out: &mut Vector<{kind}>, s: {kind}): void {{ out.push(s); if (out.length % 50 == 49) {{ note(out, s * 0.5); }} }}\n"
            + functions + f"function main(): void {{\n    let items = [{', '.join(make() for _ in range(4))}];\n    let out = Vector<{kind}>.new();\n" + calls + "    println(out);\n}\n")


def build(source, out, flags):
    done = subprocess.run([DOOM, "build", "--backend", "native", *flags, *FLAGS, source, "-o", out], capture_output=True, text=True)
    return "" if done.returncode == 0 else done.stderr[-2000:]


def run(path):
    try:
        done = subprocess.run([*RUNNER.split(), path], capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return "too long"
    return done.stdout + done.stderr + str(done.returncode)


def check(number):
    pick = random.Random(f"{SEED}/{number}")
    base = os.path.abspath(f"{OUT}/{number}")
    source = base + ".dm"
    with open(source, "w") as file:
        file.write(program(pick))
    suffix = ".exe" if os.name == "nt" else ""
    files = [source, base + "-debug" + suffix, base + "-release" + suffix]
    for path, flags in ((files[1], []), (files[2], ["--release"])):
        problem = build(source, path, flags)
        if problem:
            return f"{source} does not compile: {problem}"
    first, second = run(files[1]).split("\n"), run(files[2]).split("\n")
    if first != second:
        at = next((n for n, (one, two) in enumerate(zip(first, second)) if one != two), min(len(first), len(second)))
        return f"{source}, line {at + 1} of the output\n  debug:   {first[at:at + 1]}\n  release: {second[at:at + 1]}"
    for path in files:
        os.remove(path)
    return None


def main():
    print(f"seed {SEED}, {WORKERS} at once")
    count, problems, number = 0, 0, 0
    with ThreadPoolExecutor(WORKERS) as pool:
        while time.time() < END:
            for result in pool.map(check, range(number, number + WORKERS * 2)):
                count += 1
                if result:
                    problems += 1
                    print(result, flush=True)
            number += WORKERS * 2
    print(f"{count} programs with seed {SEED}, {count * FUNCTIONS * 3} calls, {problems} problems")
    sys.exit(problems != 0)


main()
