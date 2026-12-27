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
        run.arg("run").arg(&compiler).arg("--");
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
    let invalid_kind = command()
        .args(["emit", "--kind", "llvm-ir"])
        .arg(&example)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert_eq!(invalid_kind.status.code(), Some(1));
    assert!(!output.exists());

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

    let imported = directory.join("malformed-module.dm");
    let importing = directory.join("importing.dm");
    std::fs::write(&imported, "@").unwrap();
    std::fs::write(&importing, r#"import { f } from "./malformed-module";"#).unwrap();
    let rejected = command().arg("check").arg(importing).output().unwrap();
    assert_eq!(rejected.status.code(), Some(2), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout)
            .contains("malformed-module.dm:0: error: invalid syntax"),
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
            .contains("malformed-module.dm:17: error: type checking or bytecode lowering failed"),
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
