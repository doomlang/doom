"""Compare the machine code of the compiler with what a C compiler makes.

    python3 tools/backends.py [SEED] [SECONDS]

Writes random programs that always compile: arithmetic on every type, structs
of many shapes that functions take and return, loops, closures, and enums.
Both versions must print the same and stop with the same message. Programs
that differ remain in target/backends. DOOM_TEST_FLAGS adds flags like
--target, and DOOM_TEST_RUNNER names a program that runs the results.
"""
import os
import random
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
SEED = int(sys.argv[1]) if len(sys.argv) > 1 else int(time.time())
END = time.time() + (float(sys.argv[2]) if len(sys.argv) > 2 else 50)
WORKERS = max(1, (os.cpu_count() or 2) // 2)
DOOM = os.environ.get("DOOM_TEST_BINARY", "build/doom")
# Mistakes of the optimizer that the compiler finds itself stop it.
os.environ["DOOM_STRICT"] = "1"
FLAGS = os.environ.get("DOOM_TEST_FLAGS", "").split()
RUNNER = os.environ.get("DOOM_TEST_RUNNER", "").split()
OUT = f"target/backends/{sys.argv[1] if len(sys.argv) > 1 else 0}"
os.makedirs(OUT, exist_ok=True)

INTEGERS = ["i8", "i16", "i32", "i64", "isize", "u8", "u16", "u32", "u64", "usize", "i128", "u128"]
FLOATS = ["f32", "f64"]
SCALARS = INTEGERS + FLOATS + ["bool"]


def bits(name):
    return 64 if name.endswith("size") else int(name[1:])


def bounds(name):
    size = bits(name)
    return (-(1 << size - 1), (1 << size - 1) - 1) if name[0] == "i" else (0, (1 << size) - 1)


def pick_kind(pick):
    return pick.choice(["u16", "u32", "u32", "u64", "u64", "i32", "i64"])


class Program:
    def __init__(self, pick):
        self.pick = pick
        self.structs = {}
        self.functions = []
        self.lines = []
        self.count = 0
        self.returns = {}

    def name(self):
        self.count += 1
        return f"v{self.count}"

    def literal(self, kind):
        pick = self.pick
        if kind == "bool":
            return pick.choice(["true", "false"])
        if kind in FLOATS:
            return f"({pick.choice(['0.0', '1.0', '-2.5', '1e9', '0.1', '-3e-5', '1e300' if kind == 'f64' else '1e30', '255.5'])} as {kind})"
        if kind in INTEGERS:
            low, high = bounds(kind)
            value = pick.choice([0, 1, 2, 3, 7, high, low, high - 1, high // 2, pick.randint(low, high), pick.randint(0, 100)])
            # Literals have at most 64 bits.
            value = max(-(1 << 63) + 1, min((1 << 63) - 1, value))
            return f"same<{kind}>({value})"
        if kind.startswith("["):
            inner, size = kind[1:-1].split("; ")
            return "[" + ", ".join(self.literal(inner) for _ in range(int(size))) + "]"
        if kind in ENUMS:
            return pick.choice([f"{kind}.Nothing", f"{kind}.One({self.literal(ENUMS[kind][0])})",
                                f"{kind}.Two({self.literal(ENUMS[kind][1])}, {self.literal(ENUMS[kind][0])})"])
        fields = self.structs[kind]
        return f"{kind} {{ " + ", ".join(f"{name}: {self.literal(of)}" for name, of in fields) + " }"

    # An expression of a type from the variables in scope.
    def value(self, kind, scope, depth=0):
        pick = self.pick
        known = [name for name, of in scope if of == kind]
        for name, of in scope:
            for field, inner in self.structs.get(of, []):
                if inner == kind:
                    known.append(f"{name}.{field}")
            if of.startswith("[") and of[1:].split(";")[0] == kind:
                known.append(f"{name}[{pick.randrange(int(of[1:-1].split('; ')[1]))}]")
        if depth > 3 or pick.random() < 0.25:
            return pick.choice(known) if known and pick.random() < 0.85 else self.literal(kind)
        deeper = lambda of: self.value(of, scope, depth + 1)
        callable = [name for name, (_, result) in self.returns.items() if result == kind]
        if callable and pick.random() < 0.3:
            name = pick.choice(callable)
            return f"{name}(" + ", ".join(deeper(of) for of in self.returns[name][0]) + ")"
        if kind == "bool":
            other = pick.choice(SCALARS)
            if other == "bool":
                return pick.choice([f"({deeper('bool')} && {deeper('bool')})", f"({deeper('bool')} || {deeper('bool')})", f"!{deeper('bool')}"])
            return f"({deeper(other)} {pick.choice(['==', '!=', '<', '<=', '>', '>='])} {deeper(other)})"
        if kind in FLOATS:
            if pick.random() < 0.2:
                return f"({deeper(pick.choice(INTEGERS + FLOATS))} as {kind})"
            return f"({deeper(kind)} {pick.choice(['+', '-', '*', '/'])} {deeper(kind)})"
        if kind in INTEGERS:
            change = pick.random()
            # Most operations never stop the program, so that it gets far.
            if change < 0.03:
                return f"({deeper(pick.choice(INTEGERS + FLOATS))} as {kind})"
            if change < 0.15:
                return f"truncate<{kind}, {(other := pick.choice(INTEGERS))}>({deeper(other)})"
            if change < 0.3:
                return f"({deeper(kind)} {pick.choice(['<<', '>>'])} {pick.randrange(bits(kind))})"
            if change < 0.45:
                low, high = bounds(kind)
                # The optimizer replaces constants, and some need more steps than others.
                constant = pick.choice([2, 3, 7, 10, 100, high, low or 5, pick.randint(2, high) >> pick.randrange(bits(kind) - 2) or 9])
                constant = max(-(1 << 63) + 1, min((1 << 63) - 1, constant))
                masked = f"(({deeper(kind)} & same<{kind}>(63)) | same<{kind}>(1))"
                divisor = pick.choices([deeper(kind), masked, f"same<{kind}>({constant})"], [1, 5, 5])[0]
                return f"({deeper(kind)} {pick.choice(['/', '%'])} {divisor})"
            if change < 0.53:
                return f"({deeper(kind)} {pick.choice(['&', '|', '^'])} {deeper(kind)})"
            if change < 0.6:
                return self.turned(kind, pick.choice(known) if known else self.literal(kind), deeper)
            if change < 0.65:
                return f"(~{deeper(kind)})"
            if change < 0.72:
                return f"({deeper('bool')} ? {deeper(kind)} : {deeper(kind)})"
            if change < 0.88:
                return f"{deeper(kind)}.{pick.choice(['wrappingAdd', 'wrappingSub', 'wrappingMul'])}({deeper(kind)})"
            if change < 0.98:
                return f"({deeper(kind)}.{pick.choice(['checkedAdd', 'checkedSub', 'checkedMul'])}({deeper(kind)}) ?? {deeper(kind)})"
            return f"({deeper(kind)} {pick.choice(['+', '-', '*'])} {deeper(kind)})"
        return pick.choice(known) if known and pick.random() < 0.7 else self.literal(kind)

    def turned(self, kind, name, deeper):
        """Work with bits that processors have instructions for."""
        pick, size = self.pick, bits(kind)
        count = pick.randrange(size)
        return pick.choice([
            f"{name}.rotateLeft({count})", f"({deeper(kind)} ^ {name}.rotateRight({count}))",
            f"({name} >> {count} & same<{kind}>({(1 << pick.randint(1, min(size - 1, 62))) - 1}))",
            f"({name} & {deeper(kind)} ^ ~{name} & {deeper(kind)})", f"({name} & {deeper(kind)} | {name} & {deeper(kind)})",
            f"({deeper(kind)} {pick.choice('&|^')} ({name} {pick.choice(['<<', '>>'])} {count}))",
        ])

    def gathered(self, number):
        """A number from bytes, mostly in one of the two usual orders."""
        pick, kind = self.pick, pick_kind(self.pick)
        count = pick.choice([n for n in (2, 4, 8, 3) if n * 8 <= bits(kind)])
        order = list(range(count))
        if pick.random() < 0.5:
            order.reverse()
        if pick.random() < 0.15:
            pick.shuffle(order)
        first = pick.choice(["", " + 1", " + 3"])
        parts = [f"list[i + {at}{first}] as {kind} << {place * 8}" for place, at in enumerate(order)]
        if pick.random() < 0.15:
            parts[pick.randrange(count)] = f"list[i] as {kind}"
        pick.shuffle(parts)
        text = pick.choice([" | ", " | ", " ^ "]).join(parts)
        write = "list[i + 1] = 7; " if pick.random() < 0.15 else ""
        return f"function join{number}(list: []mut u8, i: usize): {kind} {{ const old = list[i]; {write}return ({text}) ^ old as {kind}; }}\n"

    def show(self, name, kind):
        if kind in self.structs:
            return [line for field, of in self.structs[kind] for line in self.show(f"{name}.{field}", of)]
        if kind.startswith("["):
            return [f"println(`{name} ${{{name}}}`);"] if kind[1:].split(";")[0] in SCALARS else []
        if kind in ENUMS:
            return [f"println(match ({name}) {{ Nothing => \"nothing\".toString(), One(a) => `one ${{a}}`, Two(a, b) => `two ${{a}} ${{b}}` }});"]
        return [f"println(`{name} ${{{name}}}`);"]

    def body(self, scope, size, indent):
        pick = self.pick
        out = []
        for _ in range(size):
            change = pick.random()
            kinds = SCALARS + list(self.structs) + list(ENUMS) + ["[i32; 3]", "[u8; 5]", "[f32; 4]", "[f64; 2]", "[i64; 9]"]
            if change < 0.6:
                kind, name = pick.choice(kinds), self.name()
                text = self.value(kind, scope)
                out.append(f"let {name}: {kind} = {text};")
                scope.append((name, kind))
                out += self.show(name, kind)
            elif change < 0.8 and scope:
                changeable = [(name, of) for name, of in scope if name.startswith("v")]
                if changeable:
                    name, kind = pick.choice(changeable)
                    out.append(f"{name} = {self.value(kind, scope)};")
                    out += self.show(name, kind)
            elif change < 0.9 and indent < 3:
                index = self.name().replace("v", "i")
                inner = self.body(scope + [(index, "i32")], 2, indent + 1)
                out += [f"for (const {index} of 0..{pick.randint(1, 4)}) {{", *inner, "}"]
            else:
                inner, other = self.body(list(scope), 1, indent + 1), self.body(list(scope), 1, indent + 1)
                out += [f"if ({self.value('bool', scope)}) {{", *inner, "} else {", *other, "}"]
        return out

    def text(self):
        pick = self.pick
        for n in range(pick.randint(2, 5)):
            count = pick.randint(1, 6)
            simple = pick.choice([["f32"], ["f64"], ["u8"], SCALARS, SCALARS + list(self.structs)])
            self.structs[f"S{n}"] = [(f"f{i}", pick.choice(simple)) for i in range(count)]
        ENUMS.clear()
        for n in range(2):
            ENUMS[f"E{n}"] = (pick.choice(SCALARS), pick.choice(SCALARS))
        kinds = SCALARS + list(self.structs) + list(ENUMS) + ["[i32; 3]", "[f32; 4]", "[i64; 9]"]
        functions = []
        for n in range(pick.randint(2, 5)):
            given, result = [pick.choice(kinds) for _ in range(pick.randint(0, 11))], pick.choice(kinds)
            scope = [(f"p{i}", of) for i, of in enumerate(given)]
            inner = self.body(scope, pick.randint(0, 3), 2)
            last = self.value(result, scope)
            parameters = ", ".join(f"p{i}: {of}" for i, of in enumerate(given))
            functions.append(f"function g{n}({parameters}): {result} {{\n" + "\n".join(inner) + f"\nreturn {last};\n}}\n")
            self.returns[f"g{n}"] = (given, result)
        main = self.body([], 12, 0)
        joins = pick.randint(1, 3)
        functions += [self.gathered(n) for n in range(joins)]
        main.append("let bytes = (0..24).map((n) => (n * 83 % 256) as u8).collect();")
        main += [f"for (const i of 0..12 as usize) {{ println(join{n}(&mut bytes, i)); }}" for n in range(joins)]
        out = [f"struct {name} {{ " + " ".join(f"{field}: {of};" for field, of in fields) + " }" for name, fields in self.structs.items()]
        out += [f"enum {name} {{ Nothing, One(a: {first}), Two(a: {second}, b: {first}) }}" for name, (first, second) in ENUMS.items()]
        out = ['import { truncate } from "std/core/intrinsics";', "function same<T>(value: T): T { return value; }"] + out
        return "\n".join(out + functions) + "\nfunction main(): void {\n" + "\n".join(main) + "\n}\n"


ENUMS = {}


def run(path, backend):
    program = f"{path}.{backend}"
    environment = {**os.environ, "DOOM_BACKEND": backend, "DOOM_CACHE": f"{OUT}/cache"}
    built = subprocess.run([DOOM, "build", "--timings", *FLAGS, path, "-o", program], capture_output=True, text=True, env=environment, timeout=60)
    if built.returncode != 0:
        return ("rejected", built.stdout + built.stderr)
    done = subprocess.run([*RUNNER, program], capture_output=True, timeout=20)
    os.remove(program)
    note = "fallback\n" if backend == "native" and "using C because" in built.stderr else ""
    return (done.returncode, done.stdout + done.stderr, note)


def check(item):
    number, text = item
    path = f"{OUT}/p{number}.dm"
    with open(path, "w", encoding="utf-8") as file:
        file.write(text)
    try:
        first, second = run(path, "c"), run(path, "native")
    except subprocess.TimeoutExpired:
        return f"{path}: takes too long"
    if first[0] == "rejected" or second[0] == "rejected":
        return f"{path}: does not compile\n{(first if first[0] == 'rejected' else second)[1][:600]}"
    if first[:2] != second[:2]:
        return f"{path}: the results differ"
    if second[2]:
        return f"{path}: was translated through C"
    os.remove(path)
    return None


def programs():
    number = 0
    while time.time() < END:
        number += 1
        yield number, Program(random.Random(SEED * 100003 + number)).text()


total, problems = 0, []
with ThreadPoolExecutor(WORKERS) as pool:
    source = programs()
    while batch := [item for _, item in zip(range(WORKERS * 2), source)]:
        for problem in pool.map(check, batch):
            total += 1
            if problem:
                problems.append(problem)
                print(problem, flush=True)
        if len(problems) > 8:
            break
print(f"{total} programs with seed {SEED}, {len(problems)} problems")
sys.exit(1 if problems else 0)
