use std::{
    path::{Path, PathBuf},
    process::{Command, Output},
};

fn fixture(file: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(file)
}

fn doom(command: &str, file: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg(command)
        .arg(file)
        .output()
        .unwrap()
}

#[test]
fn cli_checks_and_runs_programs() {
    let fibonacci = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/fibonacci.dm");
    for bin in [
        env!("CARGO_BIN_EXE_doom"),
        env!("CARGO_BIN_EXE_doomc"),
        env!("CARGO_BIN_EXE_doom-bootstrap"),
    ] {
        assert!(
            Command::new(bin)
                .arg("check")
                .arg(&fibonacci)
                .status()
                .unwrap()
                .success()
        );
    }
    assert_eq!(doom("run", &fibonacci).status.code(), Some(55));
    assert_eq!(
        doom("run", &fixture("arithmetic.dm")).status.code(),
        Some(42)
    );
}

#[test]
fn cli_reports_source_locations_and_unsupported_commands() {
    for (command, file, message) in [
        (
            "check",
            "invalid_name.dm",
            ":2:12: error: unknown local 'missing'",
        ),
        ("check", "invalid_syntax.dm", ":3:1: error: expected ';'"),
        (
            "check",
            "invalid_type.dm",
            ":2:12: error: expected i32, found bool",
        ),
        (
            "run",
            "division_by_zero.dm",
            ":2:12: error: division by zero",
        ),
        ("fmt", "arithmetic.dm", "unsupported command"),
    ] {
        let result = doom(command, &fixture(file));
        assert_eq!(result.status.code(), Some(1));
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(message),
            "{result:?}"
        );
    }
}

#[test]
fn cli_emits_and_loads_bytecode() {
    let directory = std::env::temp_dir().join(format!("doom-cli-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let artifact = directory.join("arithmetic.dvm");
    let emit = || {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .args(["emit", "--kind", "bytecode"])
            .arg(fixture("arithmetic.dm"))
            .arg("-o")
            .arg(&artifact)
            .output()
            .unwrap()
    };
    let emitted = emit();
    let ran = doom("run", &artifact);
    let collision = emit();
    std::fs::write(&artifact, b"wrong version").unwrap();
    let malformed = doom("run", &artifact);
    std::fs::remove_file(&artifact).unwrap();
    std::fs::remove_dir(&directory).unwrap();

    assert!(emitted.status.success(), "{emitted:?}");
    assert_eq!(ran.status.code(), Some(42));
    assert_eq!(collision.status.code(), Some(1));
    assert_eq!(malformed.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&malformed.stderr).contains("bytecode magic"));
}

#[test]
fn cli_rejects_malformed_utf8_source() {
    let path = std::env::temp_dir().join(format!("doom-invalid-utf8-{}.dm", std::process::id()));
    std::fs::write(&path, [0xff]).unwrap();
    let result = doom("check", &path);
    std::fs::remove_file(path).unwrap();
    assert_eq!(result.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&result.stderr).contains("utf-8"));
}

#[test]
fn foreign_calls_are_native_only_and_require_unsafe() {
    let mut sources = doom_bootstrap::source::Sources::default();
    let source = sources
        .add(
            Path::new("safe.dm"),
            r#"
        extern "C" { function callee(): c_int; }
        function main(): i32 { return callee(); }
    "#
            .into(),
        )
        .unwrap();
    let errors = doom_bootstrap::semantic::check(source).unwrap_err();
    assert!(
        errors[0]
            .message
            .contains("requires an unsafe function body")
    );
    let result = doom("run", &fixture("c_round_trip.dm"));
    assert_eq!(result.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&result.stderr).contains("requires native compilation"));
}
