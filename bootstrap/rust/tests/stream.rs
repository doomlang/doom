use std::{fs, path::Path, process::Command};

#[test]
fn recoverable_streams_copy_large_files_and_report_errors() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/file_stream.dm");
    let payload: Vec<u8> = (0..=255).cycle().take(1_200_000).collect();
    let input = dir.path().join("input.bin");
    fs::write(&input, &payload).unwrap();
    let absent = dir.path().join("absent.bin");
    let doom = env!("CARGO_BIN_EXE_doom");
    let portable = dir.path().join("stream.dvm");
    let emitted = Command::new(doom)
        .args(["emit", "--kind", "bytecode"])
        .arg(&source)
        .arg("-o")
        .arg(&portable)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let mut legacy = fs::read(&portable).unwrap();
    legacy[4..8].copy_from_slice(&22u32.to_le_bytes());
    let outdated = dir.path().join("wrong-version.dvm");
    fs::write(&outdated, legacy).unwrap();
    let rejected = Command::new(doom)
        .arg("run")
        .arg(outdated)
        .output()
        .unwrap();
    assert!(!rejected.status.success(), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stderr).contains("unknown bytecode type"));

    let run = |mut command: Command, name: &str| {
        let target = dir.path().join(name);
        let result = command.args([&input, &target, &absent]).output().unwrap();
        assert_eq!(result.status.code(), Some(42), "{result:?}");
        assert_eq!(fs::read(target).unwrap(), payload);
    };
    let ported = dir.path().join("ported.dvm");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&ported)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    for (artifact, frontend) in [(&portable, "rust"), (&ported, "doom")] {
        let mut vm = Command::new(doom);
        vm.arg("run").arg(artifact).arg("--");
        run(vm, &format!("{frontend}-vm.bin"));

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
                let executable = dir.path().join(format!("{frontend}-{backend}"));
                let built = Command::new(doom)
                    .arg("build")
                    .arg(artifact)
                    .args(["--backend", backend, "-o"])
                    .arg(&executable)
                    .output()
                    .unwrap();
                assert!(built.status.success(), "{built:?}");
                run(
                    Command::new(executable),
                    &format!("{frontend}-{backend}.bin"),
                );
            }
        }
    }
}

#[test]
fn streams_follow_lexical_ownership() {
    let dir = tempfile::tempdir().unwrap();
    let program = dir.path().join("stream.dm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    for (body, expected) in [
        (
            "const moved = stream; return streamStatus(stream);",
            "use of moved file",
        ),
        ("return readByte(stream);", "expected an owned file binding"),
        (
            "const file = openRead(path); return streamStatus(file);",
            "expected an owned file stream binding",
        ),
    ] {
        fs::write(
            &program,
            format!(
                r#"
                import {{ tryOpenRead, streamStatus, openRead, readByte }} from "std/fs";
                import {{ newBuffer }} from "std/bytes";
                function main(): i32 {{
                    const path = newBuffer();
                    const stream = tryOpenRead(path);
                    {body}
                }}
                "#
            ),
        )
        .unwrap();
        let checked = Command::new(doom)
            .arg("check")
            .arg(&program)
            .output()
            .unwrap();
        assert!(!checked.status.success(), "{checked:?}");
        assert!(
            String::from_utf8_lossy(&checked.stderr).contains(expected),
            "{checked:?}"
        );
        let ported = Command::new(doom)
            .arg("run")
            .arg(&compiler)
            .args(["--fuel", "250000000", "--", "check"])
            .arg(&program)
            .output()
            .unwrap();
        assert_eq!(ported.status.code(), Some(3), "{ported:?}");
        assert!(
            String::from_utf8_lossy(&ported.stdout).contains("type checking"),
            "{ported:?}"
        );
    }
}

#[test]
fn standard_library_copies_files_through_vm_and_c11() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/std_file_copy.dm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let input = dir.path().join("input.bin");
    let payload: Vec<u8> = (0..=255).cycle().take(1_200_000).collect();
    fs::write(&input, &payload).unwrap();
    let empty = dir.path().join("empty.bin");
    fs::write(&empty, []).unwrap();
    let missing = dir.path().join("missing.bin");

    let verify = |mut command: Command, name: &str| {
        let target = dir.path().join(format!("{name}.bin"));
        let empty_target = dir.path().join(format!("{name}-empty.bin"));
        let result = command
            .args([&input, &target, &missing, &empty, &empty_target])
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(42), "{name}: {result:?}");
        assert_eq!(fs::read(target).unwrap(), payload);
        assert!(fs::read(empty_target).unwrap().is_empty());
        assert_eq!(fs::read(&input).unwrap(), payload);
    };
    let mut vm = Command::new(doom);
    vm.arg("run").arg(&source).arg("--");
    verify(vm, "vm");

    if cfg!(any(target_os = "linux", target_os = "macos")) {
        let c = dir.path().join("copy.c");
        let binary = dir.path().join("copy");
        let emitted = Command::new(doom)
            .arg("run")
            .arg(root.join("compiler/emit.dm"))
            .args(["--fuel", "250000000", "--", "emit", "--kind", "c-source"])
            .arg(&source)
            .arg("-o")
            .arg(&c)
            .arg("--std-dir")
            .arg(root.join("std"))
            .output()
            .unwrap();
        assert!(emitted.status.success(), "{emitted:?}");
        let linked = Command::new("cc")
            .args(["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-I"])
            .arg(root.join("runtime"))
            .arg(c)
            .arg(root.join("runtime/bytes.c"))
            .arg("-o")
            .arg(&binary)
            .output()
            .unwrap();
        assert!(linked.status.success(), "{linked:?}");
        verify(Command::new(binary), "c11");
    }
}
