"""Check that machine code of the compiler calls C like a C compiler does.

    python3 tools/calls.py [SEED] [SECONDS]

Writes packages with a C file and random functions. DOOM calls each function
of C, which calls one of DOOM with the same arguments and returns its result.
Both sides print what they get, and programs of both backends have to print
the same. Programs that differ remain in target/calls. DOOM_TEST_FLAGS and
DOOM_TEST_RUNNER work like those of tools/backends.py.
"""
import os
import random
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
SEED = int(sys.argv[1]) if len(sys.argv) > 1 else int(time.time())
END = time.time() + (float(sys.argv[2]) if len(sys.argv) > 2 else 50)
WORKERS = max(1, (os.cpu_count() or 2) // 2)
DOOM = os.path.abspath(os.environ.get("DOOM_TEST_BINARY", "build/doom"))
# Mistakes of the optimizer that the compiler finds itself stop it.
os.environ["DOOM_STRICT"] = "1"
FLAGS = os.environ.get("DOOM_TEST_FLAGS", "").split()
RUNNER = os.environ.get("DOOM_TEST_RUNNER", "").split()
OUT = os.path.abspath("target/calls")
os.makedirs(OUT, exist_ok=True)

NAMES = {
    "i8": "int8_t", "i16": "int16_t", "i32": "int32_t", "i64": "int64_t", "isize": "intptr_t", "u8": "uint8_t", "u16": "uint16_t",
    "u32": "uint32_t", "u64": "uint64_t", "usize": "uintptr_t", "f32": "float", "f64": "double", "bool": "bool",
}
FLOATS = ["f32", "f64"]


class Library:
    def __init__(self, pick):
        self.pick = pick
        self.structs = {}

    def scalar(self, floats):
        return self.pick.choice(FLOATS if self.pick.random() < floats else list(NAMES))

    def struct(self):
        pick = self.pick
        name = f"S{len(self.structs)}"
        floats = pick.choice([0, 0.5, 1])
        fields = []
        for n in range(pick.choice([1, 1, 2, 2, 2, 3, 3, 4, 5, 7])):
            inner = list(self.structs)
            kind = pick.choice(inner) if inner and pick.random() < 0.2 else self.scalar(floats)
            count = pick.randint(1, 4) if pick.random() < 0.2 else 0
            fields.append((f"f{n}", kind, count))
        self.structs[name] = fields

    def value(self, kind):
        """The same value for DOOM and for C."""
        pick = self.pick
        if kind == "bool":
            return pick.choice(["true", "false"])
        if kind in FLOATS:
            return f"{pick.randint(-999, 999)}.{pick.choice(['0', '5', '25'])}"
        if kind in NAMES:
            bits = 64 if kind.endswith("size") else int(kind[1:])
            low, high = (-(1 << bits - 1), (1 << bits - 1) - 1) if kind[0] == "i" else (0, (1 << bits) - 1)
            return str(pick.choice([pick.randint(low + 1, high), pick.randint(low + 1, high), high, 0, 1]))
        parts = []
        for field, of, count in self.structs[kind]:
            inner = ", ".join(self.value(of) for _ in range(max(count, 1)))
            parts.append(f"{field}: [{inner}]" if count else f"{field}: {inner}")
        return f"{kind} {{ {', '.join(parts)} }}"

    def leaves(self, path, kind):
        if kind in NAMES:
            yield path, kind
            return
        for field, of, count in self.structs[kind]:
            for n in range(max(count, 1)):
                yield from self.leaves(f"{path}.{field}[{n}]" if count else f"{path}.{field}", of)

    def show(self, label, values, in_c):
        leaves = [leaf for path, kind in values for leaf in self.leaves(path, kind)]
        if not in_c:
            # Whole numbers, because both languages print floats differently.
            text = " ".join(f"${{{path} * 4.0}}" if kind in FLOATS else f"${{{path}}}" for path, kind in leaves)
            return f"    println(`{label} {text}`);\n"
        out = f'    printf("{label}");\n'
        for path, kind in leaves:
            if kind in FLOATS:
                out += f'    printf(" %g", (double){path});\n'
            elif kind == "bool":
                out += f'    printf(" %s", {path} ? "true" : "false");\n'
            else:
                out += f'    printf(" %llu", (unsigned long long){path});\n'
        return out + '    printf("\\n");\n    fflush(stdout);\n'

    def texts(self):
        pick = self.pick
        for _ in range(pick.randint(1, 6)):
            self.struct()
        doom, c = "", "#include <stdbool.h>\n#include <stdint.h>\n#include <stdio.h>\n\n"
        for name, fields in self.structs.items():
            doom += f'@repr("C")\nstruct {name} {{\n' + "".join(
                f"    {field}: {f'[{of}; {count}]' if count else of};\n" for field, of, count in fields) + "}\n\n"
            c += f"struct {name} {{" + "".join(
                f" {NAMES.get(of, f'struct {of}')} {field}{f'[{count}]' if count else ''};" for field, of, count in fields) + " };\n"
        main, outside = "", 'extern "C" {\n'
        for n in range(12):
            kinds = [pick.choice(list(self.structs)) if pick.random() < 0.4 else self.scalar(pick.choice([0.2, 0.9]))
                     for _ in range(pick.choice([0, 1, 2, 3, 4, 5, 6, 8, 10, 14]))]
            result = pick.choice(list(self.structs)) if pick.random() < 0.6 else self.scalar(0.4)
            names = [(f"p{k}", kind) for k, kind in enumerate(kinds)]
            in_doom = ", ".join(f"{name}: {kind}" for name, kind in names)
            in_c = ", ".join(f"{NAMES.get(kind, f'struct {kind}')} {name}" for name, kind in names) or "void"
            plain = ", ".join(name for name, _ in names)
            of = NAMES.get(result, f"struct {result}")
            through = pick.random() < 0.3
            callback = f"{of} (*next)({in_c})" + (", " if names else "") if through else ""
            comma = ", " if names else ""
            pointer = f'next: extern "C" ({", ".join(kinds)}) => {result}{comma}' if through else ""
            outside += f"    function c_{n}({pointer}{in_doom}): {result};\n"
            c += f"{of} d_{n}({in_c});\n{of} c_{n}({callback}{in_c if names or not through else ''}) {{\n"
            c += self.show(f"c_{n}", names, True) + f"    {of} result = {'next' if through else f'd_{n}'}({plain});\n"
            c += self.show(f"from d_{n}", [("result", result)], True) + "    return result;\n}\n"
            doom += f'export extern "C" function d_{n}({in_doom}): {result} {{\n' + self.show(f"d_{n}", names, False)
            doom += f"    return {self.value(result)};\n}}\n\n"
            values = ", ".join(self.value(kind) for kind in kinds)
            function = f"d_{n}{comma}" if through else ""
            main += f"    const r{n} = unsafe {{ c_{n}({function}{values}) }};\n"
            main += self.show(f"from c_{n}", [(f"r{n}", result)], False)
        return doom + outside + "}\n\nexport function main(): void {\n" + main + "}\n", c


def run(path, backend):
    program = f"{path}/program-{backend}"
    environment = {**os.environ, "DOOM_BACKEND": backend, "DOOM_CACHE": f"{OUT}/cache"}
    built = subprocess.run(
        [DOOM, "build", "--timings", *FLAGS, "-o", program], capture_output=True, text=True, env=environment, timeout=90, cwd=path)
    if built.returncode != 0:
        return ("rejected", built.stdout + built.stderr)
    done = subprocess.run([*RUNNER, program], capture_output=True, timeout=20)
    return (done.returncode, done.stdout + done.stderr, "using C because" in built.stderr)


def check(item):
    number, (doom, c) = item
    path = f"{OUT}/p{number}"
    os.makedirs(f"{path}/src", exist_ok=True)
    for name, text in {
        "doom.toml": f'[package]\nname = "p{number}"\nversion = "0.1.0"\n\n[build]\nnative = ["part.c"]\n', "part.c": c, "src/main.dm": doom,
    }.items():
        with open(f"{path}/{name}", "w", encoding="utf-8") as file:
            file.write(text)
    try:
        first, second = run(path, "c"), run(path, "native")
    except subprocess.TimeoutExpired:
        return f"{path}: takes too long"
    for result in first, second:
        if result[0] == "rejected":
            return f"{path}: does not compile\n{result[1][:600]}"
    if first[:2] != second[:2]:
        lines = [pair for pair in zip(first[1].decode().splitlines(), second[1].decode().splitlines()) if pair[0] != pair[1]]
        return f"{path}: the results differ\n  C       {lines[0][0] if lines else first[0]}\n  native  {lines[0][1] if lines else second[0]}"
    if second[2]:
        return f"{path}: was translated through C"
    shutil.rmtree(path)
    return None


def libraries():
    number = 0
    while time.time() < END:
        number += 1
        yield number, Library(random.Random(SEED * 100003 + number)).texts()


total, problems = 0, []
with ThreadPoolExecutor(WORKERS) as pool:
    source = libraries()
    while batch := [item for _, item in zip(range(WORKERS * 2), source)]:
        for problem in pool.map(check, batch):
            total += 1
            if problem:
                problems.append(problem)
                print(problem, flush=True)
        if len(problems) > 8:
            break
print(f"{total} packages with seed {SEED}, {len(problems)} problems")
sys.exit(1 if problems else 0)
