#![cfg(all(
    feature = "native",
    any(
        all(target_os = "macos", target_arch = "aarch64"),
        all(target_os = "linux", target_arch = "x86_64"),
    )
))]

use std::{path::Path, process::Command};

#[test]
fn native_doom_compiler_builds_a_working_second_generation() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("compiler/emit.dm");
    let ascii = root.join("std/ascii.dm");
    let directory = tempfile::tempdir().unwrap();
    let stage1 = directory.path().join("stage1");
    let stage2 = directory.path().join("stage2.dvm");
    let fixture = directory.path().join("fibonacci.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");

    let native = Command::new(doom)
        .arg("build")
        .arg(source.as_os_str())
        .args(["--release", "-o"])
        .arg(&stage1)
        .output()
        .unwrap();
    assert!(native.status.success(), "{native:?}");
    let build = Command::new(&stage1)
        .arg(&source)
        .arg(&stage2)
        .arg(&ascii)
        .output()
        .unwrap();
    assert!(build.status.success(), "{build:?}");
    let compiled = Command::new(doom)
        .arg("run")
        .arg(&stage2)
        .arg("--")
        .arg(root.join("examples/fibonacci.dm"))
        .arg(&fixture)
        .arg(&ascii)
        .output()
        .unwrap();
    assert!(compiled.status.success(), "{compiled:?}");
    let executed = Command::new(doom)
        .arg("run")
        .arg(&fixture)
        .output()
        .unwrap();
    assert_eq!(executed.status.code(), Some(55), "{executed:?}");
}
