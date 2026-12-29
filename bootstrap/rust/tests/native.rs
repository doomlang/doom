#![cfg(all(
    feature = "native",
    any(
        all(target_os = "macos", target_arch = "aarch64"),
        all(
            target_os = "linux",
            any(target_arch = "x86_64", target_arch = "aarch64")
        ),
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
        (root.join("../../examples/loops.dm"), 55),
        (root.join("../../examples/structs.dm"), 42),
        (root.join("../../examples/buffers.dm"), 42),
        (root.join("../../examples/struct_modules/main.dm"), 42),
        (root.join("../../examples/slices.dm"), 42),
        (root.join("../../examples/modules/main.dm"), 42),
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

fn cc(args: &[&Path], flags: &[&str], output: &Path) {
    let compiler = std::env::var_os("CC").unwrap_or_else(|| "cc".into());
    let result = Command::new(compiler)
        .args(flags)
        .args(args)
        .arg("-o")
        .arg(output)
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn links_c_imports_and_exports_with_host_c_compiler() {
    let directory = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let doom = root.join("tests/fixtures/c_round_trip.dm");
    let c = directory.path().join("bridge.c");
    let harness = directory.path().join("harness.c");
    let header = directory.path().join("doom_exports.h");
    let c_object = directory.path().join("bridge.o");
    let doom_object = directory.path().join("doom.o");
    let doom_executable = directory.path().join("doom-main");
    let c_executable = directory.path().join("c-main");

    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "c-header"])
        .arg(&doom)
        .arg("-o")
        .arg(&header)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");

    let link_ir = directory.path().join("bridge.dli");
    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "link-ir"])
        .arg(&doom)
        .arg("-o")
        .arg(&link_ir)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let compiler = root.join("../../compiler/emit.dm");
    let self_hosted = directory.path().join("self-hosted.dli");
    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(&compiler)
        .args(["--", "emit", "--kind", "link-ir"])
        .arg(&doom)
        .arg("-o")
        .arg(&self_hosted)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let self_header = directory.path().join("self-exports.h");
    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "c-header"])
        .arg(&self_hosted)
        .arg("-o")
        .arg(&self_header)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    assert_eq!(
        std::fs::read(&header).unwrap(),
        std::fs::read(&self_header).unwrap()
    );
    std::fs::rename(self_header, &header).unwrap();

    let rejected = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(&link_ir)
        .output()
        .unwrap();
    assert!(!rejected.status.success(), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stderr).contains("requires native compilation"));
    let disguised = directory.path().join("bridge.dvm");
    std::fs::copy(&link_ir, &disguised).unwrap();
    let rejected = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(disguised)
        .output()
        .unwrap();
    assert!(!rejected.status.success(), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stderr).contains("invalid bytecode magic"));

    std::fs::write(
        &c,
        r#"
        #include "doom_exports.h"

        static int result;
        void c_set(int value) { result = value; }
        int c_read(void) { return result; }
        int64_t c_mix(int64_t a, int b, int64_t c, int d, int64_t e, int f,
                      int64_t g, int h, int64_t i) {
            doom_nop();
            return doom_delta(a, b) - INT64_C(4294967296) + c + d + e + f + g + h + i;
        }
    "#,
    )
    .unwrap();
    std::fs::write(
        &harness,
        r#"
        #include "doom_exports.h"
        int main(void) {
            doom_nop();
            return doom_delta(INT64_C(4294967296), -7) == INT64_C(4294967303) ? 0 : 1;
        }
    "#,
    )
    .unwrap();

    cc(
        &[&c],
        &["-std=c11", "-Wall", "-Wextra", "-Werror", "-c"],
        &c_object,
    );
    for (input, backend) in [
        (&doom, "cranelift"),
        (&doom, "llvm"),
        (&link_ir, "cranelift"),
        (&link_ir, "llvm"),
        (&self_hosted, "cranelift"),
        (&self_hosted, "llvm"),
    ] {
        build(
            input,
            &doom_executable,
            &[
                "--backend",
                backend,
                "--release",
                "--link",
                c_object.to_str().unwrap(),
            ],
        );
        assert_eq!(
            Command::new(&doom_executable).status().unwrap().code(),
            Some(98)
        );

        build(
            input,
            &doom_object,
            &["--backend", backend, "--release", "--object"],
        );
        cc(
            &[&harness, &c_object, &doom_object],
            &["-std=c11", "-Wall", "-Wextra", "-Werror"],
            &c_executable,
        );
        assert!(Command::new(&c_executable).status().unwrap().success());
        for output in [&doom_executable, &doom_object, &c_executable] {
            std::fs::remove_file(output).unwrap();
        }
    }
}

#[test]
fn native_build_failures_preserve_the_output_path() {
    let directory = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let c_imports = root.join("tests/fixtures/c_round_trip.dm");
    let fibonacci = root.join("../../examples/fibonacci.dm");
    let output = directory.path().join("program");
    let compile = |source: &Path| {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("build")
            .arg(source)
            .arg("-o")
            .arg(&output)
            .output()
            .unwrap()
    };

    let unresolved = compile(&c_imports);
    assert!(!unresolved.status.success());
    assert!(String::from_utf8_lossy(&unresolved.stderr).contains("host linker failed"));
    assert!(!output.exists());

    std::fs::write(&output, b"existing output").unwrap();
    assert!(!compile(&fibonacci).status.success());
    assert_eq!(std::fs::read(&output).unwrap(), b"existing output");
}

#[test]
fn native_slice_access_checks_negative_and_upper_bounds() {
    use std::os::unix::process::ExitStatusExt;

    let directory = tempfile::tempdir().unwrap();
    for index in [-1, 1] {
        let source = directory.path().join(format!("index-{index}.dm"));
        let output = directory.path().join(format!("index-{index}"));
        std::fs::write(&source, format!(
            "function main(): i32 {{ const data = [42]; const view: []i32 = data; return view[{index}]; }}"
        )).unwrap();
        build(&source, &output, &["--release"]);
        let status = Command::new(output)
            .current_dir(directory.path())
            .status()
            .unwrap();
        assert!(status.signal().is_some(), "{status:?}");
    }
}

#[test]
fn native_file_io_agrees_with_vm_and_preserves_existing_files() {
    use std::os::unix::process::ExitStatusExt;

    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let source = root.join("../../examples/file_io.dm");
    let working = tempfile::tempdir().unwrap();
    let output = working.path().join("example");
    std::fs::write(working.path().join("input.bin"), [255]).unwrap();
    let vm = Command::new(env!("CARGO_BIN_EXE_doom"))
        .current_dir(working.path())
        .arg("run")
        .arg(&source)
        .status()
        .unwrap();
    assert!(vm.success());
    let bytes = std::fs::read(working.path().join("output.bin")).unwrap();
    std::fs::remove_file(working.path().join("output.bin")).unwrap();
    build(&source, &output, &["--release"]);
    assert!(
        Command::new(&output)
            .current_dir(working.path())
            .status()
            .unwrap()
            .success()
    );
    assert_eq!(
        std::fs::read(working.path().join("output.bin")).unwrap(),
        bytes
    );
    let collision = Command::new(&output)
        .current_dir(working.path())
        .status()
        .unwrap();
    assert!(collision.signal().is_some(), "{collision:?}");
    assert_eq!(
        std::fs::read(working.path().join("output.bin")).unwrap(),
        bytes
    );
}

#[test]
fn native_loop_control_drops_resources_and_targets_the_innermost_loop() {
    let directory = tempfile::tempdir().unwrap();
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/loop_control.dm");
    let vm = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(&source)
        .output()
        .unwrap();
    assert_eq!(vm.status.code(), Some(42), "{vm:?}");
    for backend in ["cranelift", "llvm"] {
        let output = directory.path().join(backend);
        build(&source, &output, &["--release", "--backend", backend]);
        assert_eq!(Command::new(output).status().unwrap().code(), Some(42));
    }
}

#[test]
fn emits_optimized_llvm_ssa_and_retains_checked_arithmetic() {
    let directory = tempfile::tempdir().unwrap();
    let source = directory.path().join("optimize.dm");
    let output = directory.path().join("optimize.ll");
    std::fs::write(
        &source,
        "export extern \"C\" function checked(x: i32): i32 { return x + 1; }\n\
         function main(): i32 { return 7 * 8 - 1; }",
    )
    .unwrap();
    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "llvm-ir"])
        .arg(&source)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let listing = std::fs::read_to_string(output).unwrap();
    assert!(listing.contains("ret i32 55"), "{listing}");
    assert!(listing.contains("llvm.sadd.with.overflow.i32"), "{listing}");
    assert!(listing.contains("llvm.trap"), "{listing}");
}

#[cfg(target_os = "macos")]
#[test]
fn llvm_thin_lto_links_compiler_and_runtime() {
    let directory = tempfile::tempdir().unwrap();
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/loop_control.dm");
    let output = directory.path().join("lto");
    build(&source, &output, &["--release", "--lto"]);
    assert_eq!(Command::new(output).status().unwrap().code(), Some(42));
}

#[test]
fn rejects_c_exports_that_shadow_terminal_runtime_symbols() {
    let directory = tempfile::tempdir().unwrap();
    let source = directory.path().join("stdout.dm");
    let output = directory.path().join("stdout");
    std::fs::write(
        &source,
        r#"import { println } from "std/io";
           export extern "C" function puts(value: i32): i32 { return value; }
           function main(): i32 { println("hello"); return 0; }"#,
    )
    .unwrap();
    for backend in ["cranelift", "llvm"] {
        let rejected = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("build")
            .arg(&source)
            .args(["--backend", backend, "-o"])
            .arg(&output)
            .output()
            .unwrap();
        assert!(!rejected.status.success(), "{rejected:?}");
        assert!(String::from_utf8_lossy(&rejected.stderr).contains("conflicts with std/io"));
        assert!(!output.exists());
    }
}

#[test]
fn rejects_link_ir_exports_that_conflict_with_runtime_services() {
    let directory = tempfile::tempdir().unwrap();
    let source = directory.path().join("input.dm");
    let artifact = directory.path().join("input.dli");
    let output = directory.path().join("program");
    std::fs::write(
        &source,
        r#"import { newBuffer } from "std/bytes";
           export extern "C" function close(value: i32): i32 { return value; }
           function main(): i32 { const bytes = newBuffer(); return 0; }"#,
    )
    .unwrap();
    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "link-ir"])
        .arg(source)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    for backend in ["cranelift", "llvm"] {
        let rejected = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("build")
            .arg(&artifact)
            .args(["--backend", backend, "-o"])
            .arg(&output)
            .output()
            .unwrap();
        assert!(!rejected.status.success(), "{rejected:?}");
        assert!(
            String::from_utf8_lossy(&rejected.stderr).contains("conflicts with the DOOM runtime")
        );
        assert!(!output.exists());
    }
}

#[test]
fn simd_wraps_and_checks_lane_bounds_on_both_backends() {
    let directory = tempfile::tempdir().unwrap();
    let example = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/simd.dm");
    let bounds = directory.path().join("bounds.dm");
    std::fs::write(
        &bounds,
        r#"import { i32x4, lane } from "std/simd";
           function main(): i32 { return lane(i32x4(1, 2, 3, 4), -1); }"#,
    )
    .unwrap();
    for backend in ["cranelift", "llvm"] {
        let output = directory.path().join(backend);
        build(&example, &output, &["--backend", backend, "--release"]);
        let result = Command::new(output).output().unwrap();
        assert_eq!(result.status.code(), Some(42), "{result:?}");
        let output = directory.path().join(format!("{backend}-bounds"));
        build(&bounds, &output, &["--backend", backend, "--release"]);
        assert!(!Command::new(output).status().unwrap().success());
    }
}
