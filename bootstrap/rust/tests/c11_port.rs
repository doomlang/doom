#![cfg(any(target_os = "linux", target_os = "macos"))]

use std::{fs, path::Path, process::Command};

#[test]
fn doom_lowers_scalar_programs_to_c11() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let doom = env!("CARGO_BIN_EXE_doom");
    let compiler = root.join("compiler/emit.dm");
    let emitted = |input: &Path, output: &Path| {
        Command::new(doom)
            .arg("run")
            .arg(&compiler)
            .args(["--fuel", "250000000", "--", "emit", "--kind", "c-source"])
            .arg(input)
            .arg("-o")
            .arg(output)
            .output()
            .unwrap()
    };
    let build = |input: &Path, name: &str| {
        let c = dir.path().join(format!("{name}.c"));
        let executable = dir.path().join(name);
        let lowered = emitted(input, &c);
        assert!(lowered.status.success(), "{name}: {lowered:?}");
        let linked = Command::new("cc")
            .args(["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror"])
            .arg(c)
            .arg("-o")
            .arg(&executable)
            .output()
            .unwrap();
        assert!(linked.status.success(), "{name}: {linked:?}");
        executable
    };
    let hello = dir.path().join("hello.dm");
    fs::write(&hello, r#"import { println } from "std/io"; function main(): i32 { println("Hello, world!"); return 0; }"#).unwrap();
    for (name, input, status, stdout) in [
        ("fib", root.join("examples/fibonacci.dm"), 55, ""),
        ("modules", root.join("examples/modules/main.dm"), 42, ""),
        ("slices", root.join("examples/slices.dm"), 42, ""),
        ("simd", root.join("examples/simd.dm"), 42, ""),
        ("hello", hello, 0, "Hello, world!\n"),
    ] {
        let executable = build(&input, name);
        let result = Command::new(executable).output().unwrap();
        let vm = Command::new(doom).arg("run").arg(input).output().unwrap();
        assert_eq!(result.status.code(), Some(status), "{result:?}");
        assert_eq!(result.status.code(), vm.status.code(), "{vm:?}");
        assert_eq!(result.stdout, stdout.as_bytes());
        assert_eq!(result.stdout, vm.stdout);
    }

    let scalar = dir.path().join("scalar.dm");
    fs::write(
        &scalar,
        r#"
        function worker(i: i64): i64 {
            let at = i;
            let sum: i64 = 0;
            while (at > 0) {
                at = at - 1;
                if (at == 3) { continue; }
                if (at == 1) { break; }
                sum = sum + at;
            }
            return sum;
        }
        function main(): i32 {
            const min: i64 = -9223372036854775808;
            const big: i64 = 42;
            const x = big as i32;
            if (!(min < 0 && worker(7) == 17)) { return 1; }
            return x;
        }
    "#,
    )
    .unwrap();
    let run = Command::new(build(&scalar, "scalar")).output().unwrap();
    assert_eq!(run.status.code(), Some(42), "{run:?}");

    let trap = dir.path().join("trap.dm");
    for (index, body) in [
        "const x: i32 = 2147483647; return x + 1;",
        "const x: i64 = 4294967338; return x as i32;",
        "const x: i64 = -9223372036854775808; return (-x) as i32;",
        "const x: i32 = -2147483648; return x / -1;",
        "const x: i32 = -2147483648; return x % -1;",
        "const x = [1]; return x[-1];",
    ]
    .into_iter()
    .enumerate()
    {
        fs::write(&trap, format!("function main(): i32 {{ {body} }}")).unwrap();
        let result = Command::new(build(&trap, &format!("trap-{index}")))
            .output()
            .unwrap();
        use std::os::unix::process::ExitStatusExt;
        assert!(result.status.signal().is_some(), "{body}: {result:?}");
        assert!(
            !Command::new(doom)
                .arg("run")
                .arg(&trap)
                .output()
                .unwrap()
                .status
                .success()
        );
    }

    fs::write(
        &trap,
        r#"
        import { i32x4, lane } from "std/simd";
        function main(): i32 { return lane(i32x4(1, 2, 3, 4), 4); }
    "#,
    )
    .unwrap();
    let result = Command::new(build(&trap, "trap-lane")).output().unwrap();
    assert!(!result.status.success(), "{result:?}");

    let package = dir.path().join("app");
    fs::create_dir(&package).unwrap();
    fs::write(
        package.join("doom.toml"),
        "[package]\nname = 'app'\nentry = 'main.dm'\n",
    )
    .unwrap();
    let entry = package.join("main.dm");
    fs::write(&entry, "function main(): i32 { return 42; }").unwrap();
    let lock = Command::new(doom)
        .args(["pkg", "lock"])
        .arg(&package)
        .output()
        .unwrap();
    assert!(lock.status.success(), "{lock:?}");
    let from_package = dir.path().join("package.c");
    let report = Command::new(doom)
        .arg("run")
        .arg(&compiler)
        .args(["--fuel", "250000000", "--", "pkg", "emit"])
        .arg(&package)
        .args(["--kind", "c-source", "-o"])
        .arg(&from_package)
        .output()
        .unwrap();
    assert!(report.status.success(), "{report:?}");
    let standalone = dir.path().join("standalone.c");
    let report = emitted(&entry, &standalone);
    assert!(report.status.success(), "{report:?}");
    assert_eq!(
        fs::read(from_package).unwrap(),
        fs::read(standalone).unwrap()
    );

    let occupied = dir.path().join("occupied.c");
    fs::write(&occupied, "existing output").unwrap();
    let rejected = emitted(&root.join("examples/fibonacci.dm"), &occupied);
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert_eq!(fs::read_to_string(occupied).unwrap(), "existing output");
}

#[test]
fn doom_c11_links_scalar_imports_and_exports() {
    let dir = tempfile::tempdir().unwrap();
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let source = dir.path().join("bridge.dm");
    let generated = dir.path().join("bridge.c");
    let bridge = dir.path().join("host.c");
    let executable = dir.path().join("bridge");
    fs::write(
        &source,
        r#"
        extern "C" {
            function scale(value: i64, factor: c_int): i64;
            function observe(value: c_int): void;
        }
        export extern "C" unsafe function run_scale(value: i64): i64 {
            observe(-7);
            return scale(value, 3);
        }
        export extern "C" function reset(): void { return; }
        export extern "C" function identity_i32(value: c_int): c_int { return value; }
        "#,
    )
    .unwrap();
    fs::write(
        &bridge,
        r#"
        #include <stdint.h>
        extern int64_t run_scale(int64_t);
        extern int32_t identity_i32(int32_t);
        extern void reset(void);
        static int32_t observed;
        int64_t scale(int64_t value, int32_t factor) { return value * factor; }
        void observe(int32_t value) { observed = value; }
        int main(void) {
            reset();
            if (run_scale(INT64_C(-4294967297)) != INT64_C(-12884901891)) return 1;
            return observed == -7 && identity_i32(-42) == -42 ? 42 : 2;
        }
        "#,
    )
    .unwrap();
    let emit = |input: &Path, output: &Path| {
        Command::new(doom)
            .arg("run")
            .arg(&compiler)
            .args(["--fuel", "250000000", "--", "emit", "--kind", "c-source"])
            .arg(input)
            .arg("-o")
            .arg(output)
            .output()
            .unwrap()
    };
    let report = emit(&source, &generated);
    assert!(report.status.success(), "{report:?}");
    let linked = Command::new("cc")
        .args(["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror"])
        .arg(&generated)
        .arg(&bridge)
        .arg("-o")
        .arg(&executable)
        .output()
        .unwrap();
    assert!(linked.status.success(), "{linked:?}");
    let status = Command::new(executable).status().unwrap();
    assert_eq!(status.code(), Some(42));

    let conflict = dir.path().join("conflict.dm");
    fs::write(
        &conflict,
        r#"export extern "C" function dm_f0(): i32 { return 0; }"#,
    )
    .unwrap();
    let absent = dir.path().join("conflict.c");
    let report = emit(&conflict, &absent);
    assert_eq!(report.status.code(), Some(3), "{report:?}");
    assert!(!absent.exists());

    let entry = dir.path().join("entry.dm");
    let entry_c = dir.path().join("entry.c");
    fs::write(
        &entry,
        r#"export extern "C" function main(): i32 { return 42; }"#,
    )
    .unwrap();
    let report = emit(&entry, &entry_c);
    assert!(report.status.success(), "{report:?}");
    let entry_executable = dir.path().join("entry");
    let linked = Command::new("cc")
        .args(["-std=c11", "-Wall", "-Wextra", "-Werror"])
        .arg(entry_c)
        .arg("-o")
        .arg(&entry_executable)
        .output()
        .unwrap();
    assert!(linked.status.success(), "{linked:?}");
    assert_eq!(
        Command::new(entry_executable).status().unwrap().code(),
        Some(42)
    );
}

#[test]
fn doom_c11_lowers_buffer_intrinsics_and_program_arguments() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let doom = env!("CARGO_BIN_EXE_doom");
    let compiler = root.join("compiler/emit.dm");
    let emit = |input: &Path, output: &Path| {
        Command::new(doom)
            .arg("run")
            .arg(&compiler)
            .args(["--fuel", "250000000", "--", "emit", "--kind", "c-source"])
            .arg(input)
            .arg("-o")
            .arg(output)
            .arg("--std-dir")
            .arg(root.join("std"))
            .output()
            .unwrap()
    };
    for (name, source, args, expected, stdout) in [
        ("buffers", "examples/buffers.dm", &[][..], 42, ""),
        (
            "cli",
            "examples/cli.dm",
            &["upper", "Doom café"][..],
            0,
            "DOOM CAFé
",
        ),
        (
            "literal",
            "bootstrap/rust/tests/fixtures/append_literal.dm",
            &[][..],
            0,
            "DOOM café",
        ),
        (
            "json",
            "bootstrap/rust/tests/fixtures/json_document.dm",
            &[r#"{"x":[1,true]}"#][..],
            0,
            "1 0 14 6\n3 1 4 3\n2 5 13 6\n4 6 7 5\n5 8 12 6\n",
        ),
        (
            "varint",
            "bootstrap/rust/tests/fixtures/std_varint.dm",
            &[][..],
            42,
            "",
        ),
    ] {
        let c = dir.path().join(format!("{name}.c"));
        let executable = dir.path().join(name);
        let source = root.join(source);
        let lowered = emit(&source, &c);
        assert!(lowered.status.success(), "{name}: {lowered:?}");
        let linked = Command::new("cc")
            .args(["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-I"])
            .arg(root.join("runtime"))
            .arg(c)
            .arg(root.join("runtime/bytes.c"))
            .arg("-o")
            .arg(&executable)
            .output()
            .unwrap();
        assert!(linked.status.success(), "{name}: {linked:?}");
        let result = Command::new(executable).args(args).output().unwrap();
        let vm = Command::new(doom)
            .arg("run")
            .arg(source)
            .args(["--fuel", "40000000", "--"])
            .args(args)
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(expected), "{result:?}");
        assert_eq!(result.status.code(), vm.status.code(), "{vm:?}");
        assert_eq!(result.stdout, stdout.as_bytes());
        assert_eq!(result.stdout, vm.stdout);
    }

    let conflict = dir.path().join("conflict.dm");
    let rejected = dir.path().join("conflict.c");
    for symbol in ["free", "strcmp", "dirfd", "fstatat"] {
        fs::write(
            &conflict,
            format!(
                r#"
                import {{ newBuffer }} from "std/bytes";
                export extern "C" function {symbol}(): void {{ const buf = newBuffer(); }}
                "#
            ),
        )
        .unwrap();
        let report = emit(&conflict, &rejected);
        assert_eq!(report.status.code(), Some(3), "{symbol}: {report:?}");
        assert!(
            String::from_utf8_lossy(&report.stdout).contains(&format!(
                "conflicts with the generated program or runtime: {symbol}"
            )),
            "{report:?}"
        );
        assert!(!rejected.exists(), "{symbol}");
    }
}

#[test]
fn doom_c11_lowers_legacy_files_streams_and_checksums() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let doom = env!("CARGO_BIN_EXE_doom");
    let compiler = root.join("compiler/emit.dm");
    let checksum_source = dir.path().join("checksum.dm");
    fs::write(&checksum_source, r#"
        import { argBytes, newBuffer } from "std/bytes";
        import { appendSha256Hex, appendFileSha256Hex } from "std/checksum";
        import { bytesEqual } from "std/buffer";
        function main(): i32 {
            const path = argBytes(0);
            const bytes = argBytes(1);
            const memory = newBuffer();
            const file = newBuffer();
            if (!appendSha256Hex(&bytes, &mut memory) || !appendFileSha256Hex(&path, &mut file)) { return 1; }
            if (!bytesEqual(&memory, &file)) { return 2; }
            return 42;
        }
    "#).unwrap();
    let build = |source: &Path, name: &str, digest: bool| {
        let c = dir.path().join(format!("{name}.c"));
        let executable = dir.path().join(name);
        let lowered = Command::new(doom)
            .arg("run")
            .arg(&compiler)
            .args(["--fuel", "250000000", "--", "emit", "--kind", "c-source"])
            .arg(source)
            .arg("-o")
            .arg(&c)
            .arg("--std-dir")
            .arg(root.join("std"))
            .output()
            .unwrap();
        assert!(lowered.status.success(), "{name}: {lowered:?}");
        let mut cc = Command::new("cc");
        cc.args(["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-I"])
            .arg(root.join("runtime"))
            .arg(c)
            .arg(root.join("runtime/bytes.c"));
        if digest {
            cc.arg("-DDOOM_SHA256");
            if cfg!(target_os = "linux") {
                cc.arg("-lcrypto");
            }
        }
        let linked = cc.arg("-o").arg(&executable).output().unwrap();
        assert!(linked.status.success(), "{name}: {linked:?}");
        executable
    };

    let legacy = build(&root.join("examples/file_io.dm"), "legacy", false);
    fs::write(dir.path().join("input.bin"), [255]).unwrap();
    let result = Command::new(legacy)
        .current_dir(dir.path())
        .output()
        .unwrap();
    assert!(result.status.success(), "{result:?}");
    assert_eq!(fs::read(dir.path().join("output.bin")).unwrap(), [255]);

    let paths = build(&root.join("examples/runtime_paths.dm"), "paths", false);
    let output_prefix = dir.path().join("paths-copy");
    let result = Command::new(paths)
        .arg(dir.path().join("input.bin"))
        .arg(output_prefix)
        .output()
        .unwrap();
    assert!(result.status.success(), "{result:?}");
    assert_eq!(fs::read(dir.path().join("paths-copy.o")).unwrap(), [255]);

    let streams = build(
        &root.join("bootstrap/rust/tests/fixtures/file_stream.dm"),
        "streams",
        false,
    );
    let input = dir.path().join("input-big.bin");
    let output = dir.path().join("output-big.bin");
    let bytes: Vec<u8> = (0..=255).cycle().take(1_200_000).collect();
    fs::write(&input, &bytes).unwrap();
    let result = Command::new(streams)
        .arg(input)
        .arg(&output)
        .arg(dir.path().join("missing"))
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
    assert_eq!(fs::read(output).unwrap(), bytes);

    let bounded = build(
        &root.join("bootstrap/rust/tests/fixtures/recoverable_files.dm"),
        "bounded",
        false,
    );
    let small = dir.path().join("small.bin");
    let missing = dir.path().join("missing-bounded");
    let new_file = dir.path().join("bounded-copy");
    fs::write(&small, [0, 1, 2, 255]).unwrap();
    let result = Command::new(bounded)
        .arg(small)
        .arg(missing)
        .arg(&new_file)
        .arg(dir.path().join("input-big.bin"))
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
    assert_eq!(fs::read(new_file).unwrap(), [58, 0, 1, 2, 255]);

    let checksum = build(&checksum_source, "checksum", true);
    let input = dir.path().join("checksum-input");
    fs::write(&input, "abc").unwrap();
    let result = Command::new(checksum)
        .arg(input)
        .arg("abc")
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
}

#[test]
fn c11_streams_large_function_bodies_with_cross_chunk_branches() {
    let dir = tempfile::tempdir().unwrap();
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let source = dir.path().join("large.dm");
    let output = dir.path().join("large.c");
    let executable = dir.path().join("large");
    let doom = env!("CARGO_BIN_EXE_doom");
    let payload = "z".repeat(4096);
    let line = format!("println(\"{payload}\");\n");
    fs::write(
        &source,
        format!(
            r#"import {{ println }} from "std/io";
            function large(n: i32): i32 {{
                let remaining = n;
                while (remaining > 0) {{
                    if (remaining != 2) {{
                        {}
                    }}
                    remaining = remaining - 1;
                }}
                return 55;
            }}
            function main(): i32 {{ return large(3); }}"#,
            line.repeat(70),
        ),
    )
    .unwrap();

    let emitted = Command::new(doom)
        .arg("run")
        .arg(compiler)
        .args(["--fuel", "800000000", "--", "emit", "--kind", "c-source"])
        .arg(&source)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let c = fs::read_to_string(&output).unwrap();
    let (_, after_first_print) = c.split_once("DM_CHECK(puts(").unwrap();
    let (rest_of_body, _) = after_first_print.split_once("\n}\n").unwrap();
    assert!(rest_of_body.len() > 1024 * 1024);
    let linked = Command::new("cc")
        .args(["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror"])
        .arg(output)
        .arg("-o")
        .arg(&executable)
        .output()
        .unwrap();
    assert!(linked.status.success(), "{linked:?}");
    let native = Command::new(executable).output().unwrap();
    let vm = Command::new(doom).arg("run").arg(source).output().unwrap();
    assert_eq!(native.status.code(), Some(55), "{:?}", native.status);
    assert_eq!(native.status.code(), vm.status.code(), "{:?}", vm.status);
    assert_eq!(native.stdout, vm.stdout);
    assert_eq!(native.stdout, format!("{payload}\n").repeat(140).as_bytes());
}
