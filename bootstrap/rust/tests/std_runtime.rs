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
            all(target_os = "linux", target_arch = "x86_64")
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
}
