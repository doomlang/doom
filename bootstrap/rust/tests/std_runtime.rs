use std::{path::Path, process::Command};

#[test]
fn standard_files_and_paths_work_through_both_compilers() {
    let dir = tempfile::tempdir().unwrap();
    let work = dir.path();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/std_path_files.dm");
    let compiler = root.join("compiler/emit.dm");
    let built = work.join("app.dvm");
    std::fs::create_dir(work.join("input")).unwrap();
    std::fs::write(work.join("input/data.txt"), "DOOM").unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(compiler)
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&built)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    for (program, name) in [(&source, "bootstrap.txt"), (&built, "self-hosted.txt")] {
        let result = Command::new(doom)
            .current_dir(work)
            .arg("run")
            .arg(program)
            .args(["--", "DOOM", "input/data.txt", name])
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(42), "{result:?}");
        assert_eq!(std::fs::read(work.join(name)).unwrap(), b"DOOM");
    }

    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = work.join(backend);
            let result = Command::new(doom)
                .arg("build")
                .arg(&built)
                .args(["--backend", backend, "--release", "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(result.status.success(), "{result:?}");
            let output = format!("{backend}.txt");
            let run = Command::new(executable)
                .current_dir(work)
                .args(["DOOM", "input/data.txt", &output])
                .output()
                .unwrap();
            assert_eq!(run.status.code(), Some(42), "{run:?}");
            assert_eq!(std::fs::read(work.join(output)).unwrap(), b"DOOM");
        }

        let malformed = work.join("malformed.dvm");
        let rejected_output = work.join("rejected");
        std::fs::write(&malformed, b"not bytecode").unwrap();
        let rejected = Command::new(doom)
            .arg("build")
            .arg(malformed)
            .arg("-o")
            .arg(&rejected_output)
            .output()
            .unwrap();
        assert!(!rejected.status.success(), "{rejected:?}");
        assert!(!rejected_output.exists());
    }
}

#[test]
fn sum_file_handles_integer_bounds_and_reports_bad_input() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("numbers.txt");
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/sum_file.dm");
    let run = |text| {
        std::fs::write(&input, text).unwrap();
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("run")
            .arg(&source)
            .arg("--")
            .arg(&input)
            .output()
            .unwrap()
    };
    let valid = run("  30\r\n\n-5\n17");
    assert!(valid.status.success(), "{valid:?}");
    assert_eq!(valid.stdout, b"42\n");
    let overflow = run("9223372036854775807\n1\n");
    assert_eq!(overflow.status.code(), Some(2), "{overflow:?}");
    assert!(String::from_utf8_lossy(&overflow.stdout).contains("exceeds the i64 range"));
    let invalid = run("42w\n");
    assert_eq!(invalid.status.code(), Some(2), "{invalid:?}");
    assert!(String::from_utf8_lossy(&invalid.stdout).contains("signed decimal integer"));
    let oversized = run(&" ".repeat(65537));
    assert_eq!(oversized.status.code(), Some(2), "{oversized:?}");
    assert!(String::from_utf8_lossy(&oversized.stdout).contains("exceeds 64 KiB"));
    std::fs::remove_file(&input).unwrap();
    let missing = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(&source)
        .arg("--")
        .arg(&input)
        .output()
        .unwrap();
    assert_eq!(missing.status.code(), Some(2), "{missing:?}");
    assert!(String::from_utf8_lossy(&missing.stdout).contains("input file not found"));
}

#[test]
fn recoverable_file_operations_match_on_vm_and_native_backends() {
    let dir = tempfile::tempdir().unwrap();
    let work = dir.path();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/recoverable_files.dm");
    let input = work.join("input");
    let missing = work.join("missing");
    let artifact = work.join("files.dvm");
    let oversized = work.join("oversized");
    std::fs::write(&input, [0, 1, 127, 255]).unwrap();
    std::fs::write(&oversized, vec![1; 8193]).unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let run = |mut command: Command, tag: &str| {
        let output = work.join(tag);
        let result = command
            .args([&input, &missing, &output, &oversized])
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(42), "{tag}: {result:?}");
        assert_eq!(std::fs::read(output).unwrap(), [58, 0, 1, 127, 255]);
        assert!(!missing.exists());
    };
    for (program, tag) in [(&source, "reference-vm"), (&artifact, "self-hosted-vm")] {
        let mut command = Command::new(doom);
        command.arg("run").arg(program).arg("--");
        run(command, tag);
    }
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = work.join(backend);
            let result = Command::new(doom)
                .arg("build")
                .arg(&artifact)
                .args(["--backend", backend, "--release", "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(result.status.success(), "{result:?}");
            run(Command::new(executable), &format!("{backend}-output"));
        }
    }

    let invalid = work.join("alias.dm");
    std::fs::write(
        &invalid,
        r#"
        import { newBuffer } from "std/bytes";
        import { tryReadFile } from "std/fs";
        function main(): i32 {
            const buffer = newBuffer();
            return tryReadFile(buffer, 1, buffer);
        }
        "#,
    )
    .unwrap();
    let checked = Command::new(doom)
        .arg("check")
        .arg(&invalid)
        .output()
        .unwrap();
    assert_eq!(checked.status.code(), Some(1), "{checked:?}");
    assert!(String::from_utf8_lossy(&checked.stderr).contains("must be distinct"));
    let checked = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--", "check"])
        .arg(&invalid)
        .output()
        .unwrap();
    assert_eq!(checked.status.code(), Some(3), "{checked:?}");
}

#[test]
fn sha256_matches_known_digest_in_both_compilers_and_native_backends() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("checksum.dm");
    let portable = dir.path().join("checksum.dvm");
    std::fs::write(&source, r#"
        import { argBytes, newBuffer } from "std/bytes";
        import { appendSha256Hex } from "std/checksum";
        import { bytesEqual } from "std/buffer";
        function main(): i32 {
            const input = argBytes(0);
            const expected = argBytes(1);
            const actual = newBuffer();
            if (appendSha256Hex(&input, &mut actual) && bytesEqual(&expected, &actual)) { return 42; }
            return 1;
        }
    "#).unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "100000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&portable)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let test = |mut command: Command| {
        let run = command
            .args([
                "abc",
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            ])
            .output()
            .unwrap();
        assert_eq!(run.status.code(), Some(42), "{run:?}");
    };
    for path in [&source, &portable] {
        let mut command = Command::new(doom);
        command.arg("run").arg(path).arg("--");
        test(command);
    }
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let path = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&portable)
                .args(["--backend", backend, "-o"])
                .arg(&path)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            test(Command::new(path));
        }
    }
}

#[test]
fn standard_file_checksum_streams_large_files_and_preserves_output_on_failure() {
    use sha2::{Digest, Sha256};
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("hash.dm");
    let file = dir.path().join("large");
    let missing = dir.path().join("missing");
    let bytes = vec![37; 2 * 1024 * 1024];
    std::fs::write(&file, &bytes).unwrap();
    let digest = format!("{:x}", Sha256::digest(bytes));
    std::fs::write(
        &source,
        r#"
        import { argBytes, newBuffer } from "std/bytes";
        import { appendFileSha256Hex } from "std/checksum";
        import { bytesEqual } from "std/buffer";
        function main(): i32 {
            const path = argBytes(0);
            const missing = argBytes(1);
            const expected = argBytes(2);
            const output = newBuffer();
            if (!appendFileSha256Hex(&path, &mut output)) { return 1; }
            if (appendFileSha256Hex(&missing, &mut output)) { return 2; }
            if (!bytesEqual(&output, &expected)) { return 3; }
            return 42;
        }
    "#,
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let stdout = Command::new(doom)
        .arg("run")
        .arg(&source)
        .arg("--")
        .arg(&file)
        .arg(&missing)
        .arg(digest)
        .output()
        .unwrap();
    assert_eq!(stdout.status.code(), Some(42), "{stdout:?}");
}

#[test]
fn atomic_file_writer_replaces_complete_files_and_cleans_up_failed_publication() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("replace.dm");
    let path = dir.path().join("destination");
    let invalid = dir.path().join("directory");
    std::fs::create_dir(&invalid).unwrap();
    std::fs::write(
        &source,
        r#"
        import { argBytes } from "std/bytes";
        import { writeFileAtomic } from "std/files";
        function main(): i32 {
            const path = argBytes(0);
            const bytes = argBytes(1);
            const invalid = argBytes(2);
            if (writeFileAtomic(&path, &bytes) != 0) { return 1; }
            if (writeFileAtomic(&invalid, &bytes) == 0) { return 2; }
            return 42;
        }
    "#,
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let emitted = dir.path().join("replace.dvm");
    let compiled = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "100000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&emitted)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(compiled.status.success(), "{compiled:?}");
    let test = |mut command: Command| {
        std::fs::write(&path, "original larger contents").unwrap();
        let response = command
            .arg(&path)
            .arg("new")
            .arg(&invalid)
            .output()
            .unwrap();
        assert_eq!(response.status.code(), Some(42), "{response:?}");
        assert_eq!(std::fs::read(&path).unwrap(), b"new");
        assert!(invalid.is_dir());
        assert!(!dir.path().read_dir().unwrap().any(|entry| {
            let name = entry.unwrap().file_name();
            name.to_string_lossy().starts_with(".doom-write-")
                || name.to_string_lossy().starts_with(".tmp")
        }));
    };
    let mut vm = Command::new(doom);
    vm.arg("run").arg(&emitted).arg("--");
    test(vm);
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let binary = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&emitted)
                .args(["--backend", backend, "-o"])
                .arg(&binary)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            test(Command::new(binary));
        }
    }
}

#[test]
fn standard_directory_creation_reports_existing_and_missing_paths() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("directory.dm");
    let created = dir.path().join("created");
    let missing_parent = dir.path().join("missing/child");
    std::fs::write(
        &source,
        r#"
        import { argBytes } from "std/bytes";
        import { makeDirectory } from "std/files";
        function main(): i32 {
            const path = argBytes(0);
            const missing = argBytes(1);
            if (makeDirectory(&path) != 0 || makeDirectory(&path) != 2) { return 1; }
            if (makeDirectory(&missing) != 1) { return 2; }
            return 42;
        }
    "#,
    )
    .unwrap();
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(&source)
        .arg("--")
        .arg(&created)
        .arg(&missing_parent)
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
    assert!(created.is_dir());
    assert!(!missing_parent.exists());
}

#[test]
fn json_strings_match_reference_and_preserve_output_on_failure() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/std_json.dm");
    let artifact = dir.path().join("json.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let built = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");

    let check = |command: &dyn Fn() -> Command| {
        let run = |arguments: &[&str]| command().args(arguments).output().unwrap();
        for input in ["", "DOOM", "\"\\\n\r\t\u{1}\u{1f}", "é中🙂"] {
            let encoded = run(&[input]);
            assert!(encoded.status.success(), "{encoded:?}");
            assert_eq!(
                serde_json::from_slice::<String>(&encoded.stdout).unwrap(),
                input
            );
            let quoted = serde_json::to_string(input).unwrap();
            let decoded = run(&[&quoted, "decode"]);
            assert!(decoded.status.success(), "{decoded:?}");
            assert_eq!(decoded.stdout, format!("!{input}").as_bytes());
        }
        let escaped = run(&[r#""A\u0000\/\b\f\uD83D\uDE42",2"#, "decode"]);
        assert!(escaped.status.success(), "{escaped:?}");
        assert_eq!(escaped.stdout, "!A\0/\u{8}\u{c}🙂".as_bytes());

        for bad in [
            r#""a\q""#,
            r#""a\uDE42""#,
            r#""a\uD83D""#,
            r#""a\uD83D\u0041""#,
            r#""a\u00zz""#,
            "\"a\n\"",
            "\"a\\",
            "\"unterminated",
        ] {
            let rejected = run(&[bad, "decode"]);
            assert_eq!(rejected.status.code(), Some(1), "{bad:?}: {rejected:?}");
            assert_eq!(rejected.stdout, b"!");
        }

        let ranges = run(&["é", "ranges"]);
        assert!(ranges.status.success(), "{ranges:?}");
        assert_eq!(ranges.stdout, b"!");
        let full = run(&["\"ab\"", "full"]);
        assert!(full.status.success(), "{full:?}");
    };

    for program in [&source, &artifact] {
        check(&|| {
            let mut command = Command::new(doom);
            command
                .arg("run")
                .arg(program)
                .args(["--fuel", "40000000", "--"]);
            command
        });
    }
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&artifact)
                .args(["--backend", backend, "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            check(&|| Command::new(&executable));
        }
    }
}

#[test]
fn json_document_parser_emits_preorder_ranges_and_rejects_malformed_input() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/json_document.dm");
    let artifact = dir.path().join("json.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let built = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");

    let check = |command: &dyn Fn() -> Command| {
        let run = |args: &[&str]| command().args(args).output().unwrap();
        let report = run(&[r#" {"k":[true,false,null,-0.5E+2,"é"],"k":{}} "#]);
        assert!(report.status.success(), "{report:?}");
        assert_eq!(
            std::str::from_utf8(&report.stdout).unwrap(),
            concat!(
                "1 1 44 11\n",
                "3 2 5 3\n",
                "2 6 36 9\n",
                "5 7 11 5\n",
                "6 12 17 6\n",
                "7 18 22 7\n",
                "4 23 30 8\n",
                "3 31 35 9\n",
                "3 37 40 10\n",
                "1 41 43 11\n",
            ),
        );
        for valid in [
            "[]",
            "1e999999999999999",
            "0",
            "-1",
            "42.0",
            " \t\r\nnull\n",
        ] {
            let parsed = run(&[valid]);
            assert!(parsed.status.success(), "{valid}: {parsed:?}");
        }
        for (invalid, offset) in [
            ("", "0"),
            ("[1,]", "3"),
            ("{\"x\":}", "5"),
            ("{\"x\":0,}", "7"),
            ("{\"x\" 0}", "5"),
            ("01", "1"),
            ("-01", "2"),
            ("2.", "2"),
            ("2e-", "3"),
            ("+2", "0"),
            ("true false", "5"),
            ("tru", "3"),
            ("nullx", "4"),
            (r#"{"a":"\uD800"}"#, "6"),
        ] {
            let rejected = run(&[invalid]);
            assert_eq!(rejected.status.code(), Some(1), "{invalid}: {rejected:?}");
            assert_eq!(rejected.stdout, offset.as_bytes(), "{invalid}");
        }
        let within_limit = format!("{}0{}", "[".repeat(64), "]".repeat(64));
        let parsed = run(&[&within_limit]);
        assert!(parsed.status.success(), "{parsed:?}");
        let deep = format!("{}0{}", "[".repeat(65), "]".repeat(65));
        let rejected = run(&[&deep]);
        assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
        assert_eq!(rejected.stdout, b"64");
        let full = run(&["[1]", "full"]);
        assert_eq!(full.status.code(), Some(2), "{full:?}");
        assert_eq!(full.stdout, b"1");
    };

    for program in [&source, &artifact] {
        check(&|| {
            let mut command = Command::new(doom);
            command
                .arg("run")
                .arg(program)
                .args(["--fuel", "40000000", "--"]);
            command
        });
    }
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&artifact)
                .args(["--backend", backend, "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            check(&|| Command::new(&executable));
        }
    }
}

#[test]
fn utf8_literals_append_transactionally_through_both_compilers() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/append_literal.dm");
    let artifact = dir.path().join("literal.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let check = |mut command: Command| {
        let run = command.output().unwrap();
        assert!(run.status.success(), "{run:?}");
        assert_eq!(run.stdout, "DOOM café".as_bytes());
    };
    for program in [&source, &artifact] {
        let mut command = Command::new(doom);
        command.arg("run").arg(program).args(["--fuel", "40000000"]);
        check(command);
    }
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&artifact)
                .args(["--backend", backend, "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            check(Command::new(executable));
        }
    }

    let invalid = dir.path().join("not-literal.dm");
    std::fs::write(
        &invalid,
        r#"
        import { appendLiteral, newBuffer } from "std/bytes";
        function main(): i32 {
            const out = newBuffer();
            if (appendLiteral(out, 42)) { return 1; }
            return 0;
        }
    "#,
    )
    .unwrap();
    let checked = Command::new(doom)
        .arg("check")
        .arg(invalid)
        .output()
        .unwrap();
    assert!(!checked.status.success(), "{checked:?}");
    assert!(String::from_utf8_lossy(&checked.stderr).contains("expected a string literal"));
}

#[test]
fn base64_codecs_handle_vectors_binary_and_rollback() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/base64.dm");
    let artifact = dir.path().join("base64.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");

    for program in [&source, &artifact] {
        let run = |operation: &str, input: &str| {
            Command::new(doom)
                .arg("run")
                .arg(program)
                .args(["--fuel", "40000000", "--", operation, input])
                .output()
                .unwrap()
        };
        for (text, base64) in [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foobar", "Zm9vYmFy"),
            ("café", "Y2Fmw6k="),
        ] {
            let encoded = run("encode", text);
            assert!(encoded.status.success(), "{encoded:?}");
            assert_eq!(encoded.stdout, base64.as_bytes());
            let decoded = run("decode", base64);
            assert!(decoded.status.success(), "{decoded:?}");
            assert_eq!(decoded.stdout, format!("!{text}").as_bytes());
        }
        for bad in ["Zg", "Zg==AAAA", "Zg= ", "Zg--", "Zm9vZh==", "Zm9=", "===="] {
            let decoded = run("decode", bad);
            assert_eq!(decoded.status.code(), Some(2), "{bad}: {decoded:?}");
            assert_eq!(decoded.stdout, b"!");
        }
        for (operation, input) in [("binary", ""), ("full", "Zm9vYmFy")] {
            let result = run(operation, input);
            assert!(result.status.success(), "{result:?}");
        }
    }
}

#[test]
fn uri_components_escape_bytes_and_preserve_the_output_on_failure() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/uri_component.dm");
    let artifact = dir.path().join("uri.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .arg("--std-dir")
        .arg(root.join("std"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let test = |command: &dyn Fn() -> Command| {
        let run = |operation, input| command().args([operation, input]).output().unwrap();
        for (text, escaped) in [
            ("", ""),
            ("AZaz09-._~", "AZaz09-._~"),
            ("a/b? café+#%", "a%2Fb%3F%20caf%C3%A9%2B%23%25"),
        ] {
            let encoded = run("encode", text);
            assert!(encoded.status.success(), "{encoded:?}");
            assert_eq!(encoded.stdout, escaped.as_bytes());
            let decoded = run("decode", escaped);
            assert!(decoded.status.success(), "{decoded:?}");
            assert_eq!(decoded.stdout, format!("!{text}").as_bytes());
        }
        let decoded = run("decode", "%2f+%252f%00%ff");
        assert!(decoded.status.success(), "{decoded:?}");
        assert_eq!(decoded.stdout, b"!/+%2f\0\xff");
        for bad in ["%", "abc%a", "a%0gb", "%41%zz"] {
            let rejected = run("decode", bad);
            assert_eq!(rejected.status.code(), Some(2), "{bad}: {rejected:?}");
            assert_eq!(rejected.stdout, b"!");
        }
        for (mode, input) in [("binary", ""), ("full", "ab")] {
            let result = run(mode, input);
            assert!(result.status.success(), "{result:?}");
        }
    };
    for program in [&source, &artifact] {
        test(&|| {
            let mut command = Command::new(doom);
            command
                .arg("run")
                .arg(program)
                .args(["--fuel", "40000000", "--"]);
            command
        });
    }
}
