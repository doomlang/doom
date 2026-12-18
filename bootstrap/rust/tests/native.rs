#![cfg(all(
    feature = "native",
    any(
        all(target_os = "macos", target_arch = "aarch64"),
        all(target_os = "linux", target_arch = "x86_64"),
    )
))]

use std::{path::Path, process::Command};

fn build(source: &Path, output: &Path, args: &[&str]) {
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("build")
        .arg(source)
        .arg("-o")
        .arg(output)
        .args(args)
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn cranelift_and_vm_agree_on_recursion_and_branches() {
    let directory = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let source = directory.path().join("control.dm");
    std::fs::write(
        &source,
        "
        function take(a: i32, b: i32): i32 { return a * 10 + b; }
        function main(): i32 {
            let x = 1;
            if (false && (1 / 0 == 0) || true && 2 != 3) {
                x = take(x, x = 2);
            } else {
                x = 0;
            }
            return x;
        }",
    )
    .unwrap();

    for (index, (file, expected)) in [
        (root.join("../../examples/fibonacci.dm"), 55),
        (root.join("tests/fixtures/arithmetic.dm"), 42),
        (source, 12),
    ]
    .into_iter()
    .enumerate()
    {
        let vm = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("run")
            .arg(&file)
            .status()
            .unwrap();
        assert_eq!(vm.code(), Some(expected));
        for (profile, options) in [("default", &[][..]), ("release", &["--release"][..])] {
            let output = directory.path().join(format!("{index}-{profile}"));
            build(&file, &output, options);
            assert_eq!(Command::new(output).status().unwrap().code(), vm.code());
        }
    }
}

#[test]
fn native_arithmetic_traps_match_vm_failures() {
    use std::os::unix::process::ExitStatusExt;

    let directory = tempfile::tempdir().unwrap();
    for (index, expression) in [
        "1 / 0",
        "2147483647 + 1",
        "-2147483648 / -1",
        "-2147483648 % -1",
        "big() as i32",
        "1073741824 * 3",
        "negate(-2147483648)",
    ]
    .into_iter()
    .enumerate()
    {
        let input = directory.path().join(format!("trap-{index}.dm"));
        let output = directory.path().join(format!("trap-{index}"));
        std::fs::write(
            &input,
            format!(
                "function big(): i64 {{ return 2147483648; }}
            function negate(n: i32): i32 {{ return -n; }}
            function main(): i32 {{ return {expression}; }}"
            ),
        )
        .unwrap();
        let vm = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("run")
            .arg(&input)
            .output()
            .unwrap();
        assert_eq!(vm.status.code(), Some(1));
        assert!(String::from_utf8_lossy(&vm.stderr).contains("overflow") || expression == "1 / 0");
        build(&input, &output, &["--release"]);
        let status = Command::new(&output)
            .current_dir(directory.path())
            .status()
            .unwrap();
        assert!(status.signal().is_some(), "{expression}: {status:?}");
    }
}
