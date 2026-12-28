"""Measure standalone Hello World builds and process launch times."""
import json
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
DRIVER = ROOT / "target/debug/doom"


def run(*args):
    return subprocess.run(args, check=True, stdout=subprocess.PIPE).stdout


def measure(command):
    started = time.perf_counter_ns()
    run(*command)
    return (time.perf_counter_ns() - started) / 1_000_000


def main():
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        compiler = work / "doomc"
        run(DRIVER, "build", ROOT / "compiler/emit.dm", "--release", "-o", compiler)
        dm, rs = work / "hello.dm", work / "hello.rs"
        dm.write_text('import { println } from "std/io";\n'
                      'function main(): i32 { println("Hello, world!"); return 0; }\n')
        rs.write_text('fn main() { println!("Hello, world!"); }\n')
        results = {name: [] for name in ("doom_frontend", "doom_native", "doom_total", "rustc")}
        for iteration in range(16):
            dvm = work / f"hello-{iteration}.dvm"
            doom_app, rust_app = work / f"doom-{iteration}", work / f"rust-{iteration}"
            def build_doom():
                front = measure((compiler, "emit", dm, "-o", dvm))
                native = measure((DRIVER, "build", dvm, "--release", "-o", doom_app))
                if iteration:
                    results["doom_frontend"].append(front)
                    results["doom_native"].append(native)
                    results["doom_total"].append(front + native)

            def build_rust():
                elapsed = measure(("rustc", "-O", rs, "-o", rust_app))
                if iteration:
                    results["rustc"].append(elapsed)

            for build in ((build_doom, build_rust) if iteration % 2 == 0 else (build_rust, build_doom)):
                build()
        assert run(doom_app) == run(rust_app) == b"Hello, world!\n"
        launch = {"doom": [], "rust": []}
        commands = [("doom", doom_app), ("rust", rust_app)]
        for iteration in range(200):
            for name, app in commands[::(-1 if iteration % 2 else 1)]:
                launch[name].append(measure((app,)))
        print(json.dumps({
            "host": platform.platform(),
            "rustc": run("rustc", "--version").decode().strip(),
            "doomc": run(compiler, "--version").decode().strip(),
            "build_median_ms": {name: statistics.median(times) for name, times in results.items()},
            "launch_median_ms": {name: statistics.median(times) for name, times in launch.items()},
            "bytes": {"doom_native": doom_app.stat().st_size,
                      "rust_native": rust_app.stat().st_size, "doom_dvm": dvm.stat().st_size},
        }, indent=2))


if __name__ == "__main__":
    main()
