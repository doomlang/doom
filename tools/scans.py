"""Compares scans through lists between debug builds and the optimizer.

    python3 tools/scans.py [SEED] [SECONDS]

Writes random functions that move indexes through a list, compare them with
each other, and take items and parts of the list. The optimizer removes the
checks that cannot fail, so both builds have to return the same and to stop at
the same place. Programs that differ remain in target/scans. DOOM_TEST_RUNNER
starts the programs, and DOOM_TEST_FLAGS adds flags like --target.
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
OUT = f"target/scans/{SEED}"
os.makedirs(OUT, exist_ok=True)
FUNCTIONS = 6
CALLS = 7


class Scan:
    """A function with three indexes that only sometimes stay inside of the list."""

    def __init__(self, pick, number):
        self.pick, self.number = pick, number
        self.names = ["i", "j", "k"]

    def place(self):
        return self.pick.choice(self.names)

    def size(self):
        pick = self.pick
        return pick.choice([self.place(), self.place(), self.place(), "a.length", "a.length", "n", "m", f"({pick.randint(0, 3)} as usize)"])

    def expression(self):
        pick, one, two = self.pick, self.size(), self.size()
        return pick.choice([one, one, f"{one}.min({two})", f"{one}.max({two})", f"{one} / 2", f"({one} + {two}) / 2", f"{one} + 1",
                            f"{one} - 1", f"({one} < {two} ? {one} : {two})", f"{one} & 7", f"{one} - {one}.min({two})"])

    def condition(self, name=None):
        pick = self.pick
        left, right = name or self.size(), self.size()
        text = f"{left} {pick.choice(['<', '<', '<', '<=', '!=', '>', '>=', '=='])} {right}"
        if pick.random() < 0.15:
            text += pick.choice([" && ", " || "]) + self.condition()
        return text

    def use(self):
        pick, name = self.pick, self.place()
        # Most of them are fine, or nobody gets past the first one.
        if pick.random() < 0.5:
            other = self.place()
            return pick.choice([
                f"if ({name} < a.length) {{ sum += a[{name}] as u64; }}", f"if ({name} > 0 && {name} <= a.length) {{ sum += a[{name} - 1] as u64; }}",
                f"if ({name} <= {other} && {other} <= a.length) {{ sum += a[{name}..{other}].length as u64; }}",
                f"sum += a[..{name}.min(a.length)].length as u64;",
            ])
        return pick.choice([
            f"sum += a[{name}] as u64;", f"sum += a[{name}] as u64;", f"sum += a[{name} - 1] as u64;", f"sum += a[{name}..].length as u64;",
            f"sum += a[..{name}].length as u64 * 3;", f"sum += a[{name}..{self.place()}].length as u64 * 5;",
            f"sum += a[{self.expression()}] as u64;", f"if ({self.condition()}) {{ sum = sum * 3 + {self.size()} as u64; }}",
        ])

    def loop(self, depth):
        pick, name = self.pick, self.place()
        inside = "".join(self.statement(depth + 1, name) for _ in range(pick.randint(0, 2)))
        if pick.random() < 0.6:
            test = pick.choice([f"{name} < {self.size()}", f"{name} < a.length", f"{name} != {self.size()}", f"{name} <= {self.size()}"])
            step = f"{name} += {pick.choice(['1', '1', '1', '1', '2', '3'])};"
        else:
            test = pick.choice([f"{name} > 0", f"{name} > 0", f"{name} != 0", f"{name} > {self.size()}", f"{name} >= 1"])
            step = f"{name} -= {pick.choice(['1', '1', '1', '2'])};"
        if pick.random() < 0.4:
            test += f" && a[{pick.choice([name, name, name + ' - 1'])}] {pick.choice(['<', '!=', '>'])} {pick.randint(0, 9)}"
        step = pick.choice([step, step, step, f"if ({self.condition()}) {{ {step} }} else {{ {name} += 1; }}"])
        # A loop may go on forever when something else moves its index.
        body = f"left -= 1; if (left == 0) {{ return sum; }} {inside}{step}" if pick.random() < 0.8 or "-=" in step and "else" in step else None
        if body is None:
            self.names.remove(name)
            inside = self.use() if self.names else ""
            self.names = ["i", "j", "k"]
            return f"while ({name} < {pick.choice(['a.length', 'n', 'm'])}) {{ {inside} {name} += 1; }}\n"
        order = pick.random()
        if order < 0.2:
            body = f"left -= 1; if (left == 0) {{ return sum; }} {step} {inside}"
        return f"while ({test}) {{ {body} }}\n"

    def statement(self, depth, moving=None):
        pick = self.pick
        kind = pick.random()
        if depth < 2 and kind < 0.45:
            return self.loop(depth)
        if kind < 0.75:
            return self.use() + "\n"
        name = self.place()
        if name == moving and pick.random() < 0.7:
            return self.use() + "\n"
        text = f"{name} = {self.expression()};"
        return (f"if ({self.condition()}) {{ {text} }}" if pick.random() < 0.3 else text) + "\n"

    def text(self):
        starts = [self.pick.choice(["0", "0", "n", "m", "a.length", "a.length.min(n)"]) for _ in range(3)]
        body = "".join(self.statement(0) for _ in range(self.pick.randint(3, 6)))
        return (f"function scan{self.number}(a: []u8, n: usize, m: usize): u64 {{\n"
                f"let (i, j, k) = ({starts[0]} as usize, {starts[1]} as usize, {starts[2]} as usize);\n"
                f"let (sum, left) = (0 as u64, 300);\n{body}"
                "return sum * 7 + i as u64 + j as u64 * 11 + k as u64 * 13;\n}\n")


def program(pick):
    scans = [Scan(pick, n).text() for n in range(FUNCTIONS)]
    cases = "".join(f"{n} => scan{n}(&list, n, m), " for n in range(FUNCTIONS))
    return ("import { args } from \"std/process\";\n" + "".join(scans) + "function main(): void {\n"
            "const given = args().iterate().map((text) => text.parseInteger<usize>()!).collect();\n"
            "const (which, size, n, m) = (given[0], given[1], given[2], given[3]);\n"
            "const list = (0..size).map((i) => (i * 7 % 10) as u8).collect();\n"
            f"println(match (which) {{ {cases}_ => 0 }});\n}}\n")


def build(source, out, flags):
    done = subprocess.run([DOOM, "build", "--backend", "native", *flags, *FLAGS, source, "-o", out], capture_output=True, text=True)
    return "" if done.returncode == 0 else done.stderr[-2000:]


def run(path, call):
    try:
        done = subprocess.run([*RUNNER.split(), path, *map(str, call)], capture_output=True, text=True, timeout=20)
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
    stopped = 0
    for which in range(FUNCTIONS):
        for _ in range(CALLS):
            size = pick.choice([0, 1, 2, 3, 7, 8, 20])
            call = (which, size, pick.choice([0, 1, size, size, pick.randint(0, 22)]), pick.choice([0, size, pick.randint(0, 22)]))
            first, second = run(files[1], call), run(files[2], call)
            stopped += "panic" in first
            if first != second:
                return f"{source} {' '.join(map(str, call))}\n  debug:   {first!r}\n  release: {second!r}"
    for path in files:
        os.remove(path)
    return stopped


def main():
    print(f"seed {SEED}, {WORKERS} at once")
    count, problems, stopped, number = 0, 0, 0, 0
    with ThreadPoolExecutor(WORKERS) as pool:
        while time.time() < END:
            for result in pool.map(check, range(number, number + WORKERS * 2)):
                count += 1
                if isinstance(result, str):
                    problems += 1
                    print(result, flush=True)
                else:
                    stopped += result
            number += WORKERS * 2
    print(f"{count} programs with seed {SEED}, {count * FUNCTIONS * CALLS} calls, {stopped} stopped, {problems} problems")
    sys.exit(problems != 0)


main()
