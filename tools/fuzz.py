"""Look for crashes of the compiler with damaged programs.

    python3 tools/fuzz.py [SEED] [SECONDS]

Takes declarations from the tests, removes, repeats, and replaces tokens, and
gives the result to the formatter and the compiler. Both must report errors
instead of stopping, formatting must only change white space and commas, and
the C code of accepted programs must compile. Nothing is ever executed.
Programs that fail remain in target/fuzz. Use a compiler built with --release.
"""
import glob
import os
import random
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
SEED = int(sys.argv[1]) if len(sys.argv) > 1 else int(time.time())
END = time.time() + (float(sys.argv[2]) if len(sys.argv) > 2 else 50)
WORKERS = max(1, (os.cpu_count() or 2) * 3 // 4)
DOOM = os.environ.get("DOOM_TEST_BINARY", "build/doom")
OUT = "target/fuzz"
os.makedirs(OUT, exist_ok=True)
ENVIRONMENT = {**os.environ, "DOOM_CACHE": f"{OUT}/cache"}

PATHS = sorted(glob.glob("tests/language/*.dm") + glob.glob("tests/errors/*.dm"))
TEXTS = [open(path, encoding="utf-8").read() for path in PATHS]
TOKEN = re.compile(
    r'\s+|//[^\n]*|"(?:\\.|[^"\\])*"|[A-Za-z_]\w*|\d[\w.]*|=>|\?\?|&&|\|\||[=!<>+\-*/]=|\.\.=?|.', re.S
)
POOL = [token for text in TEXTS for token in TOKEN.findall(text) if not token.isspace()]
START = re.compile(r"\n(?=(?:test|function|struct|enum|interface|extend|async|export|const) )")


def damaged(pick):
    parts = START.split(pick.choice(TEXTS))
    text = "\n".join(pick.sample(parts, min(len(parts), pick.randint(2, 8))))
    tokens = TOKEN.findall(text)
    for _ in range(pick.choice([1, 1, 2, 3, 6])):
        if not tokens:
            break
        at = pick.randrange(len(tokens))
        change = pick.random()
        if change < 0.3:
            del tokens[at]
        elif change < 0.5:
            tokens[at] = pick.choice(POOL)
        elif change < 0.7:
            tokens.insert(at, pick.choice(POOL))
        elif change < 0.85:
            other = pick.randrange(len(tokens))
            tokens[at], tokens[other] = tokens[other], tokens[at]
        else:
            tokens[at:at] = tokens[at : at + pick.randint(1, 12)]
    return "".join(tokens)


def run(*arguments):
    try:
        done = subprocess.run([DOOM, *arguments], capture_output=True, timeout=30, env=ENVIRONMENT)
    except subprocess.TimeoutExpired:
        return "timeout", ""
    return done.returncode, done.stderr.decode(errors="replace")


def problem(path, text):
    def reason(status, errors):
        found = re.search(r"panic: .*\n.*", errors)
        return found.group(0) if found else f"status {status}"

    status, errors = run("check", path)
    if status not in (0, 1):
        return reason(status, errors)
    if status == 0:
        status, errors = run("build", path, "--emit", "obj", "-o", f"{path}.o")
        if status != 0:
            found = re.search(r"error: .*", errors)
            return found.group(0) if found else reason(status, errors)
    status, errors = run("fmt", path)
    if status not in (0, 1):
        return "formatter: " + reason(status, errors)
    once = open(path, encoding="utf-8").read()
    if re.sub(r"[\s,]", "", once) != re.sub(r"[\s,]", "", text):
        return "the formatter changed the program"
    if status == 0:
        run("fmt", path)
        if open(path, encoding="utf-8").read() != once:
            return "formatting twice gives another result"
    return None


def work(worker):
    pick = random.Random(SEED * 1000 + worker)
    count, failures = 0, []
    while time.time() < END:
        text = damaged(pick)
        path = f"{OUT}/{worker}.dm"
        open(path, "w", encoding="utf-8", newline="").write(text)
        count += 1
        what = problem(path, text)
        if what:
            kept = f"{OUT}/failure-{SEED}-{worker}-{count}.dm"
            open(kept, "w", encoding="utf-8", newline="").write(text)
            failures.append((what, kept))
    return count, failures


with ThreadPoolExecutor(WORKERS) as pool:
    results = list(pool.map(work, range(WORKERS)))
print(f"{sum(count for count, _ in results)} programs with seed {SEED}")
groups = {}
for _, failures in results:
    for what, kept in failures:
        groups.setdefault(what, []).append(kept)
for what, kept in groups.items():
    print(f"\n{len(kept)} times: {what}\n  {min(kept, key=os.path.getsize)}")
sys.exit(1 if groups else 0)
