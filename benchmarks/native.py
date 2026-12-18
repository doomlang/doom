"""Compare native backends on the DOOM compiler's self-rebuild."""

import argparse
import hashlib
from pathlib import Path
import statistics
import subprocess
import tempfile
import time


def timed(command, directory):
    start = time.perf_counter()
    subprocess.run(command, cwd=directory, check=True)
    return time.perf_counter() - start


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--doom", type=Path, default=Path("target/release/doom"))
    parser.add_argument("--samples", type=int, default=5)
    options = parser.parse_args()
    if options.samples < 1:
        parser.error("--samples must be positive")

    root = Path(__file__).resolve().parents[1]
    doom = options.doom.resolve()
    source = root / "compiler/emit.dm"
    ascii_module = root / "std/ascii.dm"
    modes = [
        ("cranelift-debug", ["--backend", "cranelift"]),
        ("cranelift-release", ["--backend", "cranelift", "--release"]),
        ("llvm-release", ["--backend", "llvm", "--release"]),
    ]
    builds = {name: [] for name, _ in modes}
    rebuilds = {name: [] for name, _ in modes}
    sizes = {}
    expected_digest = None
    with tempfile.TemporaryDirectory(prefix="doom-native-benchmark-") as work:
        directory = Path(work)
        for sample in range(options.samples):
            # Rotate backend order so the same mode does not always run first.
            offset = sample % len(modes)
            for name, flags in modes[offset:] + modes[:offset]:
                compiler = directory / "doomc"
                artifact = directory / "stage.dvm"
                builds[name].append(timed(
                    [doom, "build", source, "-o", compiler, *flags], root
                ))
                rebuilds[name].append(timed(
                    [compiler, "emit", source, "-o", artifact, "--std-ascii", ascii_module],
                    root,
                ))
                sizes[name] = compiler.stat().st_size
                digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
                if expected_digest is None:
                    expected_digest = digest
                if digest != expected_digest:
                    raise RuntimeError(f"{name} produced different bootstrap bytecode")
                compiler.unlink()
                artifact.unlink()

    print(f"{options.samples} samples per mode, medians in milliseconds")
    print(f"{'backend':<20} {'build':>10} {'rebuild':>10} {'bytes':>10}")
    for name, _ in modes:
        print(
            f"{name:<20} {statistics.median(builds[name]) * 1000:10.1f}"
            f" {statistics.median(rebuilds[name]) * 1000:10.1f} {sizes[name]:10}"
        )
    print(f"Identical emitted DVM SHA-256 {expected_digest}")


if __name__ == "__main__":
    main()
