"""Compares loops over arrays between machine code and C.

    python3 tools/loops.py [SEED] [SECONDS]

Writes random functions with loops that read and write lists, calls them with
lists of many lengths, and compares the results and the failures of both
backends. Programs that differ remain in target/loops. DOOM_TEST_FLAGS adds
flags like --release, and DOOM_TEST_RUNNER starts the programs.
"""

import os
import random
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

SEED = int(sys.argv[1]) if len(sys.argv) > 1 else int(time.time())
END = time.time() + (float(sys.argv[2]) if len(sys.argv) > 2 else 50)
WORKERS = max(1, (os.cpu_count() or 2) // 2)
DOOM = os.path.abspath(os.environ.get("DOOM_TEST_BINARY", "build/doom"))
# Mistakes of the optimizer that the compiler finds itself stop it.
os.environ["DOOM_STRICT"] = "1"
FLAGS = os.environ.get("DOOM_TEST_FLAGS", "").split()
RUNNER = os.environ.get("DOOM_TEST_RUNNER", "")
OUT = f"target/loops/{SEED}"
os.makedirs(OUT, exist_ok=True)

KINDS = ["i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "f32", "f64"]


def numbers(pick, kind, count):
    """Numbers for a list. Most sums of small ones fit, and large ones show what signs do."""
    if kind[0] == "f":
        return [f"{pick.choice(['', '', '-'])}{pick.randint(0, 99)}.5" for _ in range(count)]
    bits = int(kind[1:])
    low, high = (-(1 << bits - 1) + 1, (1 << bits - 1) - 1) if kind[0] == "i" else (0, min((1 << bits) - 1, (1 << 63) - 1))
    how = pick.choice(["small", "small", "low", "any"])
    near = {"small": (0, 20), "low": (max(low, -9), 9), "any": (low, high)}[how]
    # One of them may be much larger than the others.
    rare = pick.randint(0, count * 2)
    return [str(pick.choice([low, high]) if n == rare else pick.randint(*near)) for n in range(count)]


class Loops:
    """One function with loops, and values to call it with."""

    def __init__(self, pick, number):
        self.pick, self.number, self.names = pick, number, 0
        self.kind = pick.choice(KINDS)
        self.other = pick.choice([self.kind, self.kind, pick.choice(KINDS)])

    def name(self):
        self.names += 1
        return f"i{self.names}"

    def index(self, indices):
        """A place in a list, mostly one that grows with the last index."""
        pick = self.pick
        last = indices[-1]
        sure = pick.random() < 0.7
        return pick.choice([
            last, last, last, f"{last} + {pick.choice(['1', '2', 'k'])}", f"{last} - {pick.choice(['1', 'k'])}" if not sure else last,
            f"{indices[0]} * n + {last}", f"k + {last}", f"n - 1 - {last}", f"{last} * 2" if not sure else last, f"({last} + {indices[0]}) / 2",
        ])

    def value(self, indices, depth=0):
        pick, kind = self.pick, self.kind
        if depth > 2 or pick.random() < 0.35:
            return pick.choice([f"a[{self.index(indices)}]", f"b[{self.index(indices)}]" if self.other == kind else "x", "x", "sum",
                                "(3 as " + kind + ")", self.cast(indices[-1])])
        left, right = self.value(indices, depth + 1), self.value(indices, depth + 1)
        if kind[0] == "f":
            return f"({left} {pick.choice('+-*')} {right})"
        plain = f"{left}.{pick.choice(['wrappingAdd', 'wrappingSub', 'wrappingMul'])}({right})"
        bits = int(kind[1:])
        other = self.value(indices, depth + 1)
        return pick.choice([
            plain, plain, f"({left} {pick.choice('&|^')} {right})", f"({left} {pick.choice('+-')} {right})", f"(({left}) {pick.choice(['<', '<=', '==', '!='])} {right} ? {left} : {other})",
            f"({left} >> {pick.choice([1, bits - 1])})", f"(({left} & 1) << {pick.choice([1, 3, bits - 2])})",
            f"(({left}) > {right} {pick.choice(['&&', '||'])} ({other}) < (7 as {kind}) ? {right} : (1 as {kind}))", f"({left} == {right} ? (1 as {kind}) : (0 as {kind}))",
        ])

    def cast(self, index):
        return f"(({index} % 100) as {self.kind})"

    def statement(self, indices, indent):
        pick = self.pick
        space = "    " * indent
        return pick.choice([
            f"{space}a[{self.index(indices)}] = {self.value(indices)};",
            f"{space}a[{self.index(indices)}] = {self.value(indices)};",
            f"{space}sum = {self.value(indices)};",
            f"{space}if ({self.value(indices)} > {self.value(indices)}) {{ {pick.choice(['break;', 'continue;', 'count += 1;', f'a[{self.index(indices)}] = x;'])} }}",
            f"{space}count += 1;",
        ])

    def loop(self, indices, indent):
        pick = self.pick
        space, own = "    " * indent, self.name()
        start = pick.choice(["0", "0", "1", "k", indices[-1] if indices else "2"])
        end = pick.choice(["n", "n", "a.length", "b.length", "n - 1", "n + k", str(pick.randint(1, 9))])
        inner = indices + [own]
        body = [self.statement(inner, indent + 1) for _ in range(pick.randint(1, 3))]
        if len(inner) < 3 and pick.random() < 0.45:
            body.insert(pick.randrange(len(body) + 1), self.loop(inner, indent + 1))
        if pick.random() < 0.7:
            return "\n".join([f"{space}for (const {own} of {start} as usize..{end}) {{", *body, f"{space}}}"])
        step = pick.choice(["1", "1", "2", "k + 1"])
        compare = pick.choice(["<", "<", "<=", "!="]) if step == "1" else pick.choice(["<", "<="])
        if compare == "!=" and (start != "0" or "-" in end):
            compare = "<"
        # These would go on forever.
        body = [line for line in body if "continue" not in line]
        return "\n".join([f"{space}for (let {own}: usize = {start}; {own} {compare} {end}; {own} += {step}) {{", *body, f"{space}}}"])

    def plain(self):
        """A loop that can work on several numbers at once."""
        pick, kind = self.pick, self.kind
        places = ["i", "i", "i", "i + 1", "i + k", "i + 2", "i - k", "k * n + i"]

        def value(depth):
            if depth == 0 or pick.random() < 0.2:
                return pick.choice([f"a[{pick.choice(places)}]", f"b[{pick.choice(places)}]" if self.other == kind else "x", "x", f"(3 as {kind})"])
            left, right = value(depth - 1), value(depth - 1)
            other = value(depth - 1)
            test = f"({left}) {pick.choice(['<', '<=', '>', '>=', '==', '!='])} {right}"
            if kind[0] == "f":
                return pick.choice([f"({left} {pick.choice('+-*/')} {right})"] * 2 + [f"({test} ? {other} : {left})"])
            bits = int(kind[1:])
            return pick.choice([
                f"{left}.{pick.choice(['wrappingAdd', 'wrappingSub', 'wrappingMul'])}({right})", f"({left} {pick.choice('&|^')} {right})", f"({left} {pick.choice('+-')} {right})",
                f"({test} ? {other} : {left})", f"({test} {pick.choice(['&&', '||'])} ({other}) > x ? {left} : {right})", f"({test} ? (1 as {kind}) : (0 as {kind}))",
                f"({left} >> {pick.choice([1, 3, bits - 1])})", f"(({left} & 1) << {pick.choice([1, 3, bits - 2])})",
            ])

        add = f"sum += {value(1)};" if kind[0] == "f" else f"sum = sum.wrappingAdd({value(1)});"
        # A sum with more bytes than the numbers of the list
        wide = f"total += {value(1)} as {'f64' if kind[0] == 'f' else 'i64' if kind[0] == 'i' else 'u64'};" if kind not in ("f64", "u64") else add
        condition = f"{value(1)} {pick.choice(['<', '>=', '=='])} {value(0)}"
        counts = pick.choice([f"if ({condition}) {{ count += {pick.choice([1, 1, 3])}; }}", f"if ({condition}) {{}} else {{ count += 1; }}"])
        item, order = value(1), pick.choice("<>")
        extreme = pick.choice([f"sum = ({item}) {order} sum ? {item} : sum;", f"if (sum {order} ({item})) {{ sum = {item}; }}"])
        add = pick.choice([add, wide, counts, counts, extreme])
        body = [pick.choice([f"a[{pick.choice(places)}] = {value(pick.randint(0, 2))};", f"a[{pick.choice(places)}] = {value(2)};", add]) for _ in range(pick.randint(1, 3))]
        return "\n".join([f"    for (const i of {pick.choice(['0', '0', '1', 'k'])} as usize..n) {{", *("        " + line for line in body), "    }"])

    def chain(self):
        """Iterators, which count what is left of a list."""
        pick, kind = self.pick, self.kind
        source = pick.choice(["a.iterate()", "a.iterate()", "(&a[k.min(a.length)..]).iterate()", "a.iterate().skip(k)", "a.iterate().take(n)", "a.iterate().reverse()"])
        test = f"(v) => **v {pick.choice(['<', '>=', '==', '>', '!='])} x"
        wide = "f64" if kind[0] == "f" else "i64" if kind[0] == "i" else "u64"
        lines = [
            f"count += {source}.filter({test}).count();", f"total += {source}.map((v) => *v as {wide}).sum();", f"for (const v of {source}) {{ if (*v > x) {{ total += *v as {wide}; }} }}",
            f"count += {source}.zip(b.iterate()).filter((p) => *p.0 > x).count();", f"for (const (at, v) of {source}.enumerate()) {{ if (*v == x) {{ count += at; }} }}",
            f"count += {source}.map((v) => *v).findIndex((v) => v > x) ?? 7;",
            f"total += {source}.filter({test}).map((v) => *v as {wide}).sum();",
            f"count += {source}.filter({test}).filter((v) => **v != b.length as {kind}).skip({pick.randint(0, 2)}).count();",
            f"total += {source}.filter((v) => **v <= x).reduce(total, (all, v) => all + *v as {wide});",
        ]
        if kind[0] != "f":
            lines += [f"sum = {source}.filter({test}).map((v) => *v).sum();", f"for (const v of {source}) {{ if (*v <= x) {{ sum -= *v; }} }}", f"sum = *({source}.{pick.choice(['max', 'min'])}() ?? &x);", f"for (const v of a.iterateMut()) {{ *v = (*v).{pick.choice(['wrappingAdd', 'max', 'min'])}(x); }}",
                      f"if ({source}.some((v) => *v > x && *v <= sum)) {{ count += 1; }}"]
        return "    " + pick.choice(lines)

    def text(self):
        kind, other, n = self.kind, self.other, self.number
        wide = "f64" if kind[0] == "f" else "i64" if kind[0] == "i" else "u64"
        zero = "0.0" if kind[0] == "f" else "0"
        loops = "\n".join(self.pick.choice([self.plain, self.plain, self.chain, lambda: self.loop([], 1), lambda: self.loop([], 1)])() for _ in range(self.pick.randint(1, 2)))
        out = [f"function f{n}(a: []mut {kind}, b: []{other}, x: {kind}, n: usize, k: usize): ({kind}, usize, {wide}) {{",
               f"    let sum: {kind} = {zero};", "    let count: usize = 0;", f"    let total: {wide} = 0{'.0' if kind[0] == 'f' else ''};", loops,
               f"    return (sum, count, total);", "}", ""]
        for case in range(4):
            pick = self.pick
            size = pick.choice([0, 1, 2, 3, 5, 8, 16, 17, 33, 33, 66, 100])
            lengths = [max(0, pick.choice([size, size + 1, size * 2 + 3, size * (size if size < 20 else 4) + 2, size - 1])) for _ in range(2)]
            first, second = [", ".join(numbers(pick, of, length)) for of, length in ((kind, lengths[0]), (other, lengths[1]))]
            out += [f'test "{n} {case}" {{', f"    let a: Vector<{kind}> = Vector.from([{first}]);" if lengths[0] else f"    let a = Vector<{kind}>.new();",
                    f"    const b: Vector<{other}> = Vector.from([{second}]);" if lengths[1] else f"    const b = Vector<{other}>.new();",
                    f"    println(f{n}(&mut a, &b, {pick.randint(0, 9)} as {kind}, {size}, {pick.choice([0, 1, 1, 2, 3])}));", "    println(a);", "}"]
        return "\n".join(out)


def run(path, backend, flags=None):
    command = [DOOM, "test", "--jobs", "1", *(FLAGS if flags is None else flags), *(["--runner", RUNNER] if RUNNER else []), path]
    environment = {**os.environ, "DOOM_BACKEND": backend, "DOOM_CACHE": os.path.abspath(f"{OUT}/cache"), "NO_COLOR": "1"}
    done = subprocess.run(command, capture_output=True, text=True, env=environment, timeout=100)
    return re.sub(r" in [0-9.]+ ?m?s", "", done.stdout + done.stderr)


def check(number):
    pick = random.Random(SEED * 100003 + number)
    path = f"{OUT}/p{number}.dm"
    with open(path, "w", encoding="utf-8") as file:
        file.write("\n".join(Loops(pick, n).text() for n in range(6)))
    try:
        first, second = run(path, "c"), run(path, "native")
    except subprocess.TimeoutExpired:
        return f"{path}: takes too long"
    if "error:" in first:
        return f"{path}: does not compile\n{first[first.index('error:') - 60:][:500]}"
    if first != second and first.replace("-0.0", "0.0") == second.replace("-0.0", "0.0"):
        # Clang may return the wrong zero for the smallest of many numbers, so
        # a debug build decides.
        first = run(path, "native", [flag for flag in FLAGS if flag != "--release"])
    if first != second:
        for name, output in (("c", first), ("native", second)):
            with open(f"{path}.{name}.txt", "w", encoding="utf-8") as file:
                file.write(output)
        return f"{path}: the results differ"
    os.remove(path)
    return None


total, problems = 0, []
with ThreadPoolExecutor(WORKERS) as pool:
    while time.time() < END and len(problems) < 8:
        for problem in pool.map(check, range(total, total + WORKERS * 2)):
            if problem:
                problems.append(problem)
                print(problem, flush=True)
        total += WORKERS * 2
print(f"{total} programs with seed {SEED}, {len(problems)} problems")
sys.exit(1 if problems else 0)
