use std::{path::Path, process::Command};

#[test]
fn doom_discovers_matching_version_directories_in_vm_and_native_code() {
    let dir = tempfile::tempdir().unwrap();
    for folder in [
        "1.0.0",
        "1.2.0+2",
        "1.2.0+10",
        "1.9.0-beta.1",
        "2.0.0",
        "metadata",
    ] {
        std::fs::create_dir(dir.path().join(folder)).unwrap();
    }
    std::fs::write(dir.path().join("1.8.0"), "").unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink(dir.path().join("1.0.0"), dir.path().join("1.7.0")).unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let run = |mut command: Command| {
        let out = command
            .args(["discover-version", "^1"])
            .arg(dir.path())
            .output()
            .unwrap();
        assert!(out.status.success(), "{out:?}");
        assert_eq!(out.stdout, b"1.2.0+10\n");
    };
    let mut vm = Command::new(doom);
    vm.arg("run").arg(&source).arg("--");
    run(vm);

    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(target_os = "linux", target_arch = "x86_64")
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let path = dir.path().join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&source)
                .args(["--backend", backend, "-o"])
                .arg(&path)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            run(Command::new(path));
        }
    }
}
