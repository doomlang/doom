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
    let mut vm = Command::new(doom);
    vm.arg("run").arg(&portable).arg("--");
    run(vm, "vm.bin");

    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(target_os = "linux", target_arch = "x86_64")
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&portable)
                .args(["--backend", backend, "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            run(Command::new(executable), &format!("{backend}.bin"));
        }
    }
}

#[test]
fn streams_follow_lexical_ownership() {
    let dir = tempfile::tempdir().unwrap();
    let program = dir.path().join("stream.dm");
    let doom = env!("CARGO_BIN_EXE_doom");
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
    }
}
