"""Compares async functions and closures between machine code and C.

    python3 tools/waits.py [SEED] [SECONDS]

Writes random functions that wait in between, keep and move values that tell
when they are destroyed, and create closures that own something. Some calls are
canceled before they are done. Programs whose output differs between both
backends remain in target/waits. DOOM_TEST_FLAGS adds flags like --release, and
DOOM_TEST_RUNNER starts the programs.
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
OUT = f"target/waits/{SEED}"
os.makedirs(OUT, exist_ok=True)

START = """import { race, yieldNow } from "std/async";

struct Noisy {
    name: i64;
    list: Vector<i64>;

    function drop(self: &mut Noisy): void { println(`end of ${self.name} with ${self.list}`); }
}

struct Pair { left: Noisy; right: Noisy; size: i32; }

enum Choice { None, One(value: i64), Two(owner: Noisy, size: i32) }

function noisy(name: i64): Noisy { return Noisy { name: name, list: Vector.from([name, 1]) }; }

function consume(value: Noisy): i64 { return value.name + value.list.length as i64; }

async function pause(count: i64, value: i64): i64 {
    for (const _ of 0..count) { await yieldNow(); }
    return value;
}

// Cancel work that takes too long.
async function first(work: Future<i64>, limit: i64): i64 {
    let both = Vector.new();
    both.push(work);
    both.push(pause(limit, -1));
    return await race(both);
}

async function fail(count: i64): Result<i64, i64> {
    await yieldNow();
    return count % 3 == 0 ? Err(count) : Ok(count);
}
"""


class Function:
    """One function that waits, and uses those before it."""

    def __init__(self, pick, number):
        self.pick, self.number, self.names, self.lines = pick, number, 0, []
        self.numbers, self.owned, self.constants = ["a", "b"], [], []

    def name(self, letter):
        self.names += 1
        return f"{letter}{self.names}"

    def add(self, indent, text):
        self.lines.append("    " * indent + text)

    def number_(self, depth=0):
        pick = self.pick
        if depth > 1 or pick.random() < 0.5:
            return pick.choice([*self.numbers, *self.numbers, *self.constants, f"({pick.randint(0, 9)} as i64)", *(f"{name}.name" for name in self.owned),
                                *(f"{name}.list.length as i64" for name in self.owned)])
        if pick.random() < 0.15:
            return f"(await {self.wait()})"
        left, right = self.number_(depth + 1), self.number_(depth + 1)
        return pick.choice([f"({left}).wrappingAdd({right})", f"(({left}) ^ ({right}))", f"({left}).wrappingMul({right})", f"(({left}) < ({right}) ? {left} : 7)"])

    def wait(self):
        pick = self.pick
        if self.number and pick.random() < 0.4:
            return f"f{pick.randrange(self.number)}(({self.number_(2)}) & 15, {self.number_(2)})"
        return f"pause({pick.randint(0, 3)}, {self.number_(2)})"

    def block(self, indent, size, isLoop):
        known = (list(self.numbers), list(self.owned), list(self.constants))
        for _ in range(size):
            self.statement(indent, isLoop)
        self.numbers, self.owned, self.constants = known

    def statement(self, indent, isLoop):
        pick = self.pick
        kind = pick.choice(["let", "set", "set", "wait", "wait", "own", "push", "swap", "if", "loop", "borrow", "closure", "print", "pair", "array", "float", "leave",
                            "match", "lose", "result", "defer", "future"])
        if kind == "let":
            name, value = self.name("n"), self.number_()
            self.add(indent, f"let {name}: i64 = {value};")
            self.numbers.append(name)
        elif kind == "set":
            self.add(indent, f"{pick.choice(self.numbers)} = {self.number_()};")
        elif kind == "wait":
            self.add(indent, pick.choice([f"await yieldNow();", f"{pick.choice(self.numbers)} = await {self.wait()};", f"const _ = await {self.wait()};"]))
        elif kind == "own":
            name, value = self.name("o"), self.number_()
            self.add(indent, f"let {name} = noisy({value});")
            self.owned.append(name)
        elif kind == "push" and self.owned:
            self.add(indent, f"{pick.choice(self.owned)}.list.push({self.number_()});")
        elif kind == "swap" and self.owned:
            name = pick.choice(self.owned)
            keep = self.owned
            self.owned = [other for other in keep if other != name]
            self.add(indent, f"{pick.choice(self.numbers)} = consume({name});")
            if pick.random() < 0.6:
                self.add(indent, f"{pick.choice(self.numbers)} = await {self.wait()};")
            self.add(indent, f"{name} = noisy({self.number_()});")
            self.owned = keep
        elif kind == "lose":
            # Only some calls give the value away.
            name = self.name("o")
            self.add(indent, f"const {name} = noisy({self.number_()});")
            self.add(indent, f"if (({self.number_()}) % 2 == 0) {{ {pick.choice(self.numbers)} = consume({name}); }}")
            self.add(indent, "await yieldNow();")
        elif kind == "if" and indent < 5:
            self.add(indent, f"if (({self.number_()}) % {pick.randint(2, 4)} {pick.choice(['==', '!='])} 0) {{")
            self.block(indent + 1, pick.randint(1, 3), isLoop)
            if pick.random() < 0.4:
                self.add(indent, "} else {")
                self.block(indent + 1, pick.randint(1, 2), isLoop)
            self.add(indent, "}")
        elif kind == "loop" and indent < 4:
            name = self.name("i")
            self.add(indent, f"for (const {name} of 0 as i64..{pick.randint(1, 4)}) {{")
            constants = list(self.constants)
            self.constants.append(name)
            self.block(indent + 1, pick.randint(1, 4), True)
            self.constants = constants
            self.add(indent, "}")
        elif kind == "borrow":
            name, target = self.name("r"), pick.choice(self.numbers)
            keep = self.numbers
            self.numbers = [other for other in keep if other != target] or ["c"]
            self.add(indent, "{")
            self.add(indent + 1, f"const {name} = &mut {target};")
            self.add(indent + 1, f"*{name} = {self.number_()};")
            self.add(indent + 1, f"{pick.choice(self.numbers)} = await {self.wait()};")
            self.add(indent + 1, f"*{name} = (*{name}).wrappingAdd({self.number_()});")
            self.add(indent, "}")
            self.numbers = keep
        elif kind == "closure":
            name, held, value = self.name("g"), self.name("o"), self.name("n")
            self.add(indent, f"const {held} = noisy({self.number_()});")
            self.add(indent, f"let {value}: i64 = {self.number_()};")
            self.add(indent, f"const {name} = move (x: i64) => {{ {value} = {value}.wrappingAdd(x); return {value} ^ {held}.name; }};")
            if pick.random() < 0.6:
                self.add(indent, "await yieldNow();")
            for _ in range(pick.randint(1, 2)):
                self.add(indent, f"{pick.choice(self.numbers)} = {name}({self.number_(1)});")
        elif kind == "print":
            self.add(indent, f"println(`{self.number} ${{{self.number_()}}}`);")
        elif kind == "pair":
            name = self.name("p")
            self.add(indent, f"const {name} = Pair {{ left: noisy({self.number_()}), right: noisy({self.number_()}), size: {pick.randint(0, 99)} }};")
            self.add(indent, pick.choice(["await yieldNow();", ""]))
            self.add(indent, pick.choice([f"{pick.choice(self.numbers)} = consume({name}.left);", f"const _ = consume({name}.right);", f"println({name}.size);"]))
            self.add(indent, pick.choice(["await yieldNow();", "", f"if ({self.number_()} == 3) {{ return 3; }}"]))
        elif kind == "array":
            name = self.name("l")
            self.add(indent, f"let {name}: [i32; 6] = [{', '.join(str(pick.randint(0, 99)) for _ in range(6))}];")
            self.add(indent, f"{name}[(({self.number_()}) & 3) as usize] += 5;")
            self.add(indent, "await yieldNow();")
            self.add(indent, f"{pick.choice(self.numbers)} = {name}[(({self.number_()}) & 3) as usize] as i64;")
        elif kind == "float":
            name = self.name("x")
            self.add(indent, f"let {name} = {pick.randint(0, 9)}.5;")
            self.add(indent, f"{name} = {name} * ((({self.number_()}) & 255) as f64) + 1.0;")
            self.add(indent, f"await yieldNow();")
            self.add(indent, f"println({name});")
        elif kind == "leave":
            self.add(indent, f"if (({self.number_()}) % 7 == 5) {{ {pick.choice(['break;', 'continue;']) if isLoop and pick.random() < 0.7 else 'return ' + self.number_() + ';'} }}")
        elif kind == "match":
            name, one, two = self.name("c"), self.name("n"), self.name("o")
            self.add(indent, f"const {name}: Choice = match (({self.number_()}) & 3) {{ 0 => None, 1 => One({self.number_()}), _ => Two(noisy({self.number_()}), 4) }};")
            self.add(indent, pick.choice(["await yieldNow();", ""]))
            target = pick.choice(self.numbers)
            self.add(indent, f"match ({name}) {{ None => {{}}, One({one}) => {{ {target} = {one}; await yieldNow(); }}, Two({two}, _) => {{ await yieldNow(); {target} = {two}.name; }} }}")
        elif kind == "result":
            name = self.name("n")
            self.add(indent, f"const {name} = match (await fail(({self.number_()}) & 7)) {{ Ok(value) => value, Err(value) => 0 - value }};")
            self.constants.append(name)
        elif kind == "defer":
            self.add(indent, f"defer println(`left ${{{pick.choice(self.numbers)}}}`);")
        elif kind == "future":
            name, held = self.name("w"), self.name("o")
            self.add(indent, f"const {held} = noisy({self.number_()});")
            self.add(indent, f"const {name} = async move {{ await yieldNow(); return {held}.name; }};")
            self.add(indent, pick.choice([f"{pick.choice(self.numbers)} = await {name};", "await yieldNow();", ""]))

    def text(self):
        self.add(0, f"async function f{self.number}(first: i64, second: i64): i64 {{")
        self.add(1, "let (a, b, c) = (first, second, 0 as i64);")
        for _ in range(self.pick.randint(2, 9)):
            self.statement(1, False)
        self.add(1, f"println(`{self.number} ends ${{a}} ${{b}} ${{c}}`);")
        self.add(1, f"return {self.number_()};")
        self.add(0, "}")
        return "\n".join(self.lines)


def program(pick):
    parts = [START]
    for number in range(5):
        parts.append(Function(pick, number).text())
    for number in range(5):
        for case in range(3):
            call = f"f{number}({pick.randint(0, 15)}, {pick.randint(-9, 99)})"
            if case == 2:
                call = f"first({call}, {pick.randint(1, 5)})"
            parts.append(f'test "{number} {case}" {{ println(await {call}); }}')
    return "\n".join(parts) + "\n"


def run(path, backend):
    command = [DOOM, "test", "--jobs", "1", *FLAGS, *(["--runner", RUNNER] if RUNNER else []), path]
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
