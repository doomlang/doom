"""Compares vectors of `std/simd` between machine code and C.

    python3 tools/vectors.py [SEED] [SECONDS]

Writes random programs with vectors of every type, some of which fit into a
register of the processor and some do not. Programs whose output differs
between both backends remain in target/vectors. DOOM_TEST_FLAGS adds flags like
--release, and DOOM_TEST_RUNNER starts the programs.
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
OUT = f"target/vectors/{SEED}"
os.makedirs(OUT, exist_ok=True)

KINDS = {name: sizes for name, sizes in [("i8", [8, 16, 32]), ("u8", [8, 16]), ("i16", [4, 8, 16]), ("u16", [8]), ("i32", [2, 4, 8]), ("u32", [4, 8]), ("i64", [2, 4]),
                                         ("u64", [2, 4]), ("f32", [2, 4, 8]), ("f64", [2, 4])]}


class Program:
    def __init__(self, pick):
        self.pick, self.names, self.lines, self.functions = pick, 0, [], []
        # Programs with few types have more to do with each of them.
        self.types = []
        for _ in range(pick.randint(1, 3)):
            kind = pick.choice(list(KINDS))
            self.types.append((kind, pick.choice(KINDS[kind])))

    def name(self, letter):
        self.names += 1
        return f"{letter}{self.names}"

    def number(self, kind):
        pick = self.pick
        if kind[0] == "f":
            return f"({pick.choice(['0.0', '-0.0', '1.5', '-2.25', '100.0', '0.1', '1e30'])} as {kind})"
        size = int(kind[1:])
        low, high = (-(1 << size - 1), (1 << size - 1) - 1) if kind[0] == "i" else (0, (1 << size) - 1)
        value = max(-(1 << 63) + 1, min((1 << 63) - 1, pick.choice([0, 1, 2, low, high, high - 1, pick.randint(low, high), pick.randint(0, 9)])))
        return f"same<{kind}>({value})"

    def literal(self, of):
        kind, count = of
        if self.pick.random() < 0.3:
            return f"{self.type(of)}.splat({self.number(kind)})"
        return f"{self.type(of)}.from([{', '.join(self.number(kind) for _ in range(count))}])"

    def type(self, of):
        return f"simd<{of[0]}, {of[1]}>"

    def value(self, of, scope, depth=0):
        """A vector from the variables in scope."""
        pick, (kind, count) = self.pick, of
        known = [name for name, other in scope if other == of]
        if depth > 3 or pick.random() < 0.2:
            return pick.choice(known) if known and pick.random() < 0.9 else self.literal(of)
        deeper = lambda: self.value(of, scope, depth + 1)
        callable = [(name, types) for name, types, result in self.functions if result == of]
        if callable and pick.random() < 0.15:
            name, types = pick.choice(callable)
            return f"{name}({', '.join(self.value(other, scope, depth + 2) for other in types)})"
        sign = pick.choice("+-*" + ("/" if kind[0] == "f" else ""))
        ways = [lambda: f"({deeper()} {sign} {deeper()})"] * 2 + [
            lambda: f"{self.mask(of, scope, depth)}.select({deeper()}, {deeper()})", lambda: f"{deeper()}.{pick.choice(['min', 'max'])}({deeper()})",
            lambda: f"{deeper()}.withLane({pick.randrange(count)}, {self.single(of, scope, depth)})",
            lambda: f"{deeper()}.{pick.choice(['reverse()', 'map((one) => one)'])}"]
        if kind[0] != "u":
            ways.append(lambda: f"(-{deeper()})")
        if kind[0] != "f":
            shift = pick.choice(["k & 7", str(pick.randrange(int(kind[1:])))])
            ways += [lambda: f"({deeper()} {pick.choice('&|^')} {deeper()})", lambda: f"(~{deeper()})",
                     lambda: f"{deeper()}.{pick.choice(['shiftLeft', 'shiftRight'])}({shift})"]
        return pick.choice(ways)()

    def mask(self, of, scope, depth):
        pick = self.pick
        deeper = lambda: self.value(of, scope, depth + 1)
        plain = f"{deeper()}.{pick.choice(['equalTo', 'lessThan', 'atMost', 'greaterThan', 'atLeast'])}({deeper()})"
        if depth > 2 or pick.random() < 0.6:
            return plain
        return pick.choice([f"{plain}.not()", f"{plain}.{pick.choice(['and', 'or'])}({self.mask(of, scope, depth + 1)})"])

    def single(self, of, scope, depth):
        pick = self.pick
        given = self.value(of, scope, depth + 1)
        ways = [f"{given}.lane({pick.choice([str(pick.randrange(of[1])), 'k as usize % ' + str(of[1])])})", f"{given}.{pick.choice(['minLane', 'maxLane'])}()", self.number(of[0])]
        if of[0][0] != "f":
            ways.append(f"{given}.wrappingSum()")
        return pick.choice(ways)

    def block(self, scope, indent):
        pick, space = self.pick, "    " * indent
        for _ in range(pick.randint(2, 6)):
            kind = pick.choice(["let", "let", "set", "set", "loop", "if", "print", "mask"])
            of = pick.choice(self.types)
            if kind == "let":
                name = self.name("v")
                self.lines.append(f"{space}let {name} = {self.value(of, scope)};")
                scope.append((name, of))
            elif kind == "set" and scope:
                name, of = pick.choice(scope)
                self.lines.append(f"{space}{name} = {self.value(of, scope)};")
            elif kind == "loop" and indent < 3:
                self.lines.append(f"{space}for (const {self.name('i')} of 0..{pick.choice(['k % 5', '3', '2'])}) {{")
                self.block(list(scope), indent + 1)
                self.lines.append(f"{space}}}")
            elif kind == "if" and indent < 4:
                self.lines.append(f"{space}if ({self.mask(of, scope, 1)}.{pick.choice(['any', 'all'])}()) {{")
                self.block(list(scope), indent + 1)
                self.lines.append(f"{space}}}")
            elif kind == "print":
                self.lines.append(f"{space}println({self.value(of, scope)});")
            elif kind == "mask":
                self.lines.append(f"{space}println({self.mask(of, scope, 1)}.{pick.choice(['count()', 'first()', 'any()', 'all()'])});")

    def text(self):
        pick = self.pick
        self.lines = ['import { volatileRead } from "std/core/intrinsics";', "", "// No compiler can know the result.",
                      "function same<T>(value: T): T { return unsafe { volatileRead(&value as *const T) }; }", ""]
        for number in range(3):
            types, result = [pick.choice(self.types) for _ in range(pick.choice([0, 1, 2, 3, 9]))], pick.choice(self.types)
            self.lines.append(f"function f{number}({', '.join(f'p{n}: {self.type(of)}' for n, of in enumerate(types))}): {self.type(result)} {{")
            self.lines.append("    const k: u32 = 3;")
            scope = []
            for n, of in enumerate(types):
                self.lines.append(f"    let a{n} = p{n};")
                scope.append((f"a{n}", of))
            self.block(scope, 1)
            self.lines += [f"    return {self.value(result, scope)};", "}", ""]
            self.functions.append((f"f{number}", types, result))
        for number in range(6):
            self.lines += [f'test "{number}" {{', f"    const k = same<u32>({pick.randint(0, 9)});"]
            self.block([], 1)
            self.lines.append("}")
        return "\n".join(self.lines) + "\n"


def program(pick):
    return Program(pick).text()


def run(path, backend):
    # Optimizations of Clang sometimes change the sign of zero.
    command = [DOOM, "test", "--jobs", "1", *(FLAGS if backend == "native" else [flag for flag in FLAGS if flag != "--release"]), *(["--runner", RUNNER] if RUNNER else []), path]
    environment = {**os.environ, "DOOM_BACKEND": backend, "DOOM_CACHE": os.path.abspath(f"{OUT}/cache"), "NO_COLOR": "1"}
    done = subprocess.run(command, capture_output=True, text=True, env=environment, timeout=100)
    return re.sub(r" in [0-9.]+ ?m?s", "", done.stdout + done.stderr)


def check(number):
    pick = random.Random(SEED * 100003 + number)
    path = f"{OUT}/p{number}.dm"
    with open(path, "w", encoding="utf-8") as file:
        file.write(program(pick))
    try:
        first, second = run(path, "c"), run(path, "native")
    except subprocess.TimeoutExpired:
        return f"{path}: takes too long"
    if "error:" in first:
        return f"{path}: does not compile\n{first[max(0, first.index('error:') - 60):][:500]}"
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
