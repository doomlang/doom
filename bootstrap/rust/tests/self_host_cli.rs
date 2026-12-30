use std::{path::Path, process::Command};

#[test]
fn self_hosted_frontend_accepts_command_line_subcommands() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let directory = std::env::temp_dir().join(format!("doom-self-host-cli-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let compiler = directory.join("doomc.dvm");
    let output = directory.join("fibonacci.dvm");
    let example = root.join("examples/fibonacci.dm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let bootstrap = Command::new(doom)
        .args(["emit", "--kind", "bytecode"])
        .arg(root.join("compiler/emit.dm"))
        .arg("-o")
        .arg(&compiler)
        .output()
        .unwrap();
    assert!(bootstrap.status.success(), "{bootstrap:?}");

    let command = || {
        let mut run = Command::new(doom);
        run.arg("run")
            .arg(&compiler)
            .args(["--fuel", "40000000", "--"]);
        run
    };
    for options in [
        &[][..],
        &["--help"],
        &["--version"],
        &["-V"],
        &["check", "--help"],
        &["emit", "-h"],
    ] {
        let response = command().args(options).output().unwrap();
        assert!(response.status.success(), "{response:?}");
        assert!(String::from_utf8_lossy(&response.stdout).contains("doomc"));
    }
    let missing = command().arg("emit").output().unwrap();
    assert_eq!(missing.status.code(), Some(1));
    let oversized = directory.join("oversized.dm");
    std::fs::write(&oversized, vec![b' '; 1024 * 1024 + 1]).unwrap();
    let rejected = Command::new(doom)
        .arg("run")
        .arg(&compiler)
        .args(["--fuel", "100000000", "--", "check"])
        .arg(&oversized)
        .output()
        .unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stdout).contains("exceeds the 1 MiB"));
    let arena_input = directory.join("arena-limit.dm");
    let statements = "0;".repeat(32_767);
    std::fs::write(
        &arena_input,
        format!("function f(): void {{ {statements} }}"),
    )
    .unwrap();
    let rejected = Command::new(doom)
        .arg("run")
        .arg(&compiler)
        .args(["--fuel", "150000000", "--", "emit"])
        .arg(&arena_input)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout).contains(
            "arena-limit.dm: error: project syntax tree exceeds the 1 MiB bootstrap arena"
        ),
        "{rejected:?}"
    );
    assert!(!output.exists());

    let invalid_kind = command()
        .args(["emit", "--kind", "llvm-ir"])
        .arg(&example)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert_eq!(invalid_kind.status.code(), Some(1));
    assert!(!output.exists());

    for flags in [
        &["--unknown"][..],
        &["--kind", "bytecode", "--kind", "c-source"],
        &["--std-dir", "std", "--std-ascii", "std/ascii.dm"],
        &["--package-plan", "plan.dpm"],
    ] {
        let response = command()
            .arg("emit")
            .arg(&example)
            .arg("-o")
            .arg(&output)
            .args(flags)
            .output()
            .unwrap();
        assert_eq!(response.status.code(), Some(1), "{flags:?}: {response:?}");
        assert!(!output.exists());
    }

    let checked = command().arg("check").arg(&example).output().unwrap();
    assert!(checked.status.success(), "{checked:?}");

    let absent = directory.join("absent.dm");
    let checked = command().arg("check").arg(&absent).output().unwrap();
    assert_eq!(checked.status.code(), Some(3), "{checked:?}");
    assert!(
        String::from_utf8_lossy(&checked.stdout)
            .contains("absent.dm: error: could not resolve source path"),
        "{checked:?}"
    );
    let missing_import = directory.join("missing-import.dm");
    std::fs::write(
        &missing_import,
        r#"import { f } from "./missing-dependency";"#,
    )
    .unwrap();
    let checked = command().arg("check").arg(missing_import).output().unwrap();
    assert_eq!(checked.status.code(), Some(3), "{checked:?}");
    assert!(
        String::from_utf8_lossy(&checked.stdout)
            .contains("missing-dependency.dm: error: could not resolve source path"),
        "{checked:?}"
    );

    std::fs::write(&output, "existing output").unwrap();
    let checked = command()
        .arg("emit")
        .arg(&example)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert_eq!(checked.status.code(), Some(3), "{checked:?}");
    assert!(
        String::from_utf8_lossy(&checked.stdout).contains("output file already exists"),
        "{checked:?}"
    );
    assert_eq!(std::fs::read(&output).unwrap(), b"existing output");
    std::fs::remove_file(&output).unwrap();

    let importing = directory.join("import-diagnostics.dm");
    let circular = directory.join("circular.dm");
    std::fs::write(&importing, r#"import { f } from "./circular";"#).unwrap();
    std::fs::write(&circular, r#"import { g } from "./import-diagnostics";"#).unwrap();
    let rejected = command().arg("check").arg(&importing).output().unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout)
            .contains("import-diagnostics.dm: error: cyclic module import")
    );

    for (specifier, expected) in [
        ("std/json".to_owned(), "requires --std-dir DIR"),
        (
            "./wrong.txt".to_owned(),
            "expected a relative .dm import path",
        ),
        (
            format!("./{}", "a".repeat(4096)),
            "no longer than 4096 bytes",
        ),
    ] {
        std::fs::write(&importing, format!(r#"import {{ f }} from "{specifier}";"#)).unwrap();
        let rejected = command().arg("check").arg(&importing).output().unwrap();
        assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
        let diagnostic = String::from_utf8_lossy(&rejected.stdout);
        assert!(
            diagnostic.contains("import-diagnostics.dm:1:20: error:"),
            "{diagnostic}"
        );
        assert!(diagnostic.contains(expected), "{diagnostic}");
    }

    std::fs::write(&importing, r#"import { f } from "std/json";"#).unwrap();
    let rejected = command()
        .arg("check")
        .arg(&importing)
        .args(["--std-dir", &"a".repeat(4096)])
        .output()
        .unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout).contains(
            "import-diagnostics.dm:1:20: error: standard library module path exceeds 4096 bytes"
        ),
        "{rejected:?}"
    );

    let imported = directory.join("malformed-module.dm");
    let importing = directory.join("importing.dm");
    std::fs::write(&imported, "// first\r\n  @").unwrap();
    std::fs::write(&importing, r#"import { f } from "./malformed-module";"#).unwrap();
    let rejected = command().arg("check").arg(importing).output().unwrap();
    assert_eq!(rejected.status.code(), Some(2), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout)
            .contains("malformed-module.dm:2:3: error: invalid syntax"),
        "{rejected:?}"
    );

    std::fs::write(&imported, "\nexport function f(): i32 { return false; }").unwrap();
    let rejected = command()
        .arg("check")
        .arg(directory.join("importing.dm"))
        .output()
        .unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout)
            .contains("malformed-module.dm:2:17: error: type checking or bytecode lowering failed"),
        "{rejected:?}"
    );

    std::fs::write(&imported, b"// valid\r\n// \xe2\x82").unwrap();
    let rejected = command()
        .arg("check")
        .arg(directory.join("importing.dm"))
        .output()
        .unwrap();
    assert_eq!(rejected.status.code(), Some(2), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout)
            .contains("malformed-module.dm:2:4: error: invalid UTF-8 source"),
        "{rejected:?}"
    );

    let invalid = directory.join("invalid.dm");
    std::fs::write(&invalid, "function main(): i32 { return true; }").unwrap();
    let rejected = command().arg("check").arg(invalid).output().unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stdout).contains("type checking"));

    for keyword in ["break", "continue"] {
        let invalid = directory.join("invalid-loop.dm");
        std::fs::write(&invalid, format!("function main(): i32 {{ {keyword}; }}")).unwrap();
        let checked = command().arg("check").arg(&invalid).output().unwrap();
        assert_eq!(checked.status.code(), Some(3), "{checked:?}");
        let checked = Command::new(doom)
            .arg("check")
            .arg(&invalid)
            .output()
            .unwrap();
        assert_eq!(checked.status.code(), Some(1), "{checked:?}");
        assert!(
            String::from_utf8_lossy(&checked.stderr)
                .contains("loop control requires an enclosing loop")
        );
    }

    let emitted = command()
        .args(["emit", "--kind", "bytecode"])
        .arg(&example)
        .arg("-o")
        .arg(&output)
        .args(["--std-ascii"])
        .arg(root.join("std/ascii.dm"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let evaluated = Command::new(doom).arg("run").arg(output).output().unwrap();
    assert_eq!(evaluated.status.code(), Some(55), "{evaluated:?}");

    let standard = root.join("std");
    let dashed = directory.join("-binary.dm");
    std::fs::copy(
        root.join("bootstrap/rust/tests/fixtures/std_binary.dm"),
        dashed,
    )
    .unwrap();
    let reordered_output = directory.join("binary.dvm");
    let emitted = command()
        .current_dir(&directory)
        .args(["emit", "--std-dir"])
        .arg(&standard)
        .arg("--output")
        .arg(&reordered_output)
        .args(["--kind", "bytecode", "--", "-binary.dm"])
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let evaluated = Command::new(doom)
        .arg("run")
        .arg(reordered_output)
        .output()
        .unwrap();
    assert_eq!(evaluated.status.code(), Some(42), "{evaluated:?}");

    let library = directory.join("library.dm");
    let library_output = directory.join("library.dvm");
    std::fs::write(&library, "export function answer(): i32 { return 42; }").unwrap();
    let checked = command().arg("check").arg(&library).output().unwrap();
    assert!(checked.status.success(), "{checked:?}");
    let emitted = command()
        .arg("emit")
        .arg(&library)
        .arg("-o")
        .arg(&library_output)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    assert!(doom_bootstrap::bytecode::decode(&std::fs::read(library_output).unwrap()).is_ok());

    std::fs::write(&library, "export function answer(): i32 { return false; }").unwrap();
    let checked = command().arg("check").arg(&library).output().unwrap();
    assert_eq!(checked.status.code(), Some(3), "{checked:?}");
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn syntax_tools_report_usage_before_reading_positional_arguments() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    for (tool, usage) in [("main.dm", "doom-syntax"), ("tree.dm", "doom-tree")] {
        let run = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("run")
            .arg(root.join("compiler").join(tool))
            .output()
            .unwrap();
        assert_eq!(run.status.code(), Some(1), "{run:?}");
        assert!(String::from_utf8_lossy(&run.stdout).contains(usage));
    }
}

#[test]
fn self_hosted_checks_c_signatures_and_unsafe_calls() {
    let dir = tempfile::tempdir().unwrap();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = dir.path().join("input.dm");
    let portable = dir.path().join("input.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let run = |options: &[&str]| {
        let mut command = Command::new(doom);
        command
            .arg("run")
            .arg(root.join("compiler/emit.dm"))
            .arg("--")
            .args(options);
        command
    };
    for text in [
        r#"extern "C" { function f(n: i32): i32; } function main(): i32 { return f(1); }"#,
        r#"extern "C" { function f(n: bool): i32; }"#,
        r#"extern "C" { function f<T>(n: T): T; }"#,
        r#"extern "C" { function main(): i32; }"#,
        r#"export extern "C" function uint_least64_t(): i32 { return 0; }"#,
        r#"unsafe function f(): i32 { return 1; } function main(): i32 { return f(); }"#,
        r#"unsafe function f<T>(n: T): T { return n; } function main(): i32 { return f<i32>(1); }"#,
    ] {
        std::fs::write(&source, text).unwrap();
        let checked = run(&["check"]).arg(&source).output().unwrap();
        assert_eq!(checked.status.code(), Some(3), "{text}: {checked:?}");
    }
    std::fs::write(
        &source,
        r#"extern "C" { function f(n: i32): i32; } unsafe function main(): i32 { return f(1); }"#,
    )
    .unwrap();
    let checked = run(&["check"]).arg(&source).output().unwrap();
    assert!(checked.status.success(), "{checked:?}");
    let rejected = run(&["emit"])
        .arg(&source)
        .arg("-o")
        .arg(&portable)
        .output()
        .unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stdout).contains("requires emit --kind link-ir"));
    assert!(!portable.exists());
}
