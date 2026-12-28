use std::{fs, path::Path, process::Command};

#[test]
fn doom_validates_generated_package_metadata_and_rejects_bad_graphs() {
    let dir = tempfile::tempdir().unwrap();
    let app = dir.path().join("app");
    let lib = dir.path().join("lib");
    fs::create_dir(&app).unwrap();
    fs::create_dir(&lib).unwrap();
    let manifest = app.join("doom.toml");
    let lock = app.join("doom.lock");
    let source = "[package]\nname = \"app\"\nentry = 'main.dm'\nversion = \"1.0.0\"\n\n[dependencies]\nlib = { path = \"../lib\", version = \"^1\" } # local\n";
    fs::write(&manifest, source).unwrap();
    fs::write(
        lib.join("doom.toml"),
        "[package]\nname = \"lib\"\nentry = \"main.dm\"\nversion = \"1.0.0\"\n",
    )
    .unwrap();
    fs::write(app.join("main.dm"), "function main(): i32 { return 42; }").unwrap();
    fs::write(
        lib.join("main.dm"),
        "export function answer(): i32 { return 42; }",
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let generated = Command::new(doom)
        .args(["pkg", "lock"])
        .arg(&app)
        .output()
        .unwrap();
    assert!(generated.status.success(), "{generated:?}");
    let locked = fs::read_to_string(&lock).unwrap();

    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let artifact = dir.path().join("compiler.dvm");
    let built = Command::new(doom)
        .args(["emit", "--kind", "bytecode"])
        .arg(compiler)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");
    let validate = || {
        Command::new(doom)
            .arg("run")
            .arg(&artifact)
            .args(["--", "validate-package"])
            .arg(&manifest)
            .arg(&lock)
            .output()
            .unwrap()
    };
    let verify_all = || {
        Command::new(doom)
            .arg("run")
            .arg(&artifact)
            .args(["--", "validate-package"])
            .arg(&manifest)
            .arg(&lock)
            .arg(lib.join("doom.toml"))
            .output()
            .unwrap()
    };
    let valid_all = verify_all();
    assert!(valid_all.status.success(), "{valid_all:?}");
    let dependency = lib.join("doom.toml");
    let original = fs::read_to_string(&dependency).unwrap();
    fs::write(&dependency, format!("{original}# changed after locking\n")).unwrap();
    let stale = verify_all();
    assert_eq!(stale.status.code(), Some(3), "{stale:?}");
    fs::write(&dependency, original).unwrap();

    let selected = Command::new(doom)
        .arg("run")
        .arg(&artifact)
        .args([
            "--",
            "select-version",
            "^1",
            "1.1.0",
            "2.0.0",
            "1.2.0-rc.1",
            "1.1.1+2",
            "1.1.1+10",
        ])
        .output()
        .unwrap();
    assert!(selected.status.success(), "{selected:?}");
    assert_eq!(selected.stdout, b"1.1.1+10\n");
    let valid = validate();
    assert!(valid.status.success(), "{valid:?}");
    for bad in [
        source.replace("entry = 'main.dm'", "entry = '/main.dm'"),
        source.replace("name = \"app\"", "name = \"other\""),
        source.replace("\"1.0.0\"", "\"01.0.0\""),
        format!("{source}# changed after locking\n"),
        source.replace("^1", ">=, 2"),
        format!("{source}lib = {{ path = \"../lib\" }}\n"),
        format!("{source}\0invalid"),
    ] {
        fs::write(&manifest, bad).unwrap();
        let failure = validate();
        assert_eq!(failure.status.code(), Some(3), "{failure:?}");
    }
    fs::write(&manifest, source).unwrap();
    for bad in [
        locked
            .rsplit_once("version = \"1.0.0\"")
            .map(|(before, after)| format!("{before}version = \"2.0.0\"{after}"))
            .unwrap(),
        locked.replace("version = 1", "version = 2"),
        locked.replace("lib = 1", "lib = 99"),
        locked.replace("lib = 1", "lib = 0"),
        locked.replace("lib = 1", "other = 1"),
        locked.replace(
            "[package.dependencies]\nlib = 1",
            "[package.dependencies]\nlib = 1\nlib = 1",
        ),
        format!("{locked}back = 0\n"),
        locked.replace("manifest_sha256 = \"", "manifest_sha256 = \"z"),
    ] {
        fs::write(&lock, bad).unwrap();
        let failure = validate();
        assert_eq!(failure.status.code(), Some(3), "{failure:?}");
        assert!(String::from_utf8_lossy(&failure.stdout).contains("doom.lock:"));
    }
}

#[test]
fn doom_package_parser_accepts_dotted_keys_subtables_and_escape_sequences() {
    let dir = tempfile::tempdir().unwrap();
    let app = dir.path().join("app");
    let lib = dir.path().join("lib");
    fs::create_dir(&app).unwrap();
    fs::create_dir(&lib).unwrap();
    fs::write(
        lib.join("doom.toml"),
        "[package]\nname = 'lib'\nentry = 'main.dm'\nversion = '1.2.0'\n",
    )
    .unwrap();
    fs::write(
        lib.join("main.dm"),
        "export function answer(): i32 { return 42; }",
    )
    .unwrap();
    fs::write(
        app.join("main.dm"),
        r#"import { answer } from "pkg/lib"; function main(): i32 { return answer(); }"#,
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let command = |action: &str| {
        let mut run = Command::new(doom);
        run.arg("run").arg(&compiler).args(["--", action]);
        run
    };
    let manifest = app.join("doom.toml");
    let cases = [
        r#"
[package]
name = "a\u0070p"
"e\u006etry" = "main\u002edm"
[dependencies."l\u0069b"]
path = "../l\u0069b"
version = "^1"
"#,
        r#"
package.name = 'app'
package.entry = 'main.dm'
dependencies.lib.path = '../lib'
dependencies.lib.version = '^1'
"#,
        r#"
[package]
name = 'app'
entry = 'main.dm'
[dependencies]
lib.path = '../lib'
lib.version = '^1'
"#,
        r#"
[package]
name = """
app"""
entry = """main.\
   dm"""
[dependencies.lib]
path = '''
../lib'''
version = """^1"""
"#,
    ];
    for (index, text) in cases.into_iter().enumerate() {
        fs::write(&manifest, text).unwrap();
        let generated = Command::new(doom)
            .args(["pkg", "lock"])
            .arg(&app)
            .output()
            .unwrap();
        assert!(generated.status.success(), "case {index}: {generated:?}");
        let lock = app.join(format!("ported-{index}.lock"));
        let emitted = command("lock-package")
            .arg(&app)
            .arg(&lock)
            .output()
            .unwrap();
        assert!(emitted.status.success(), "case {index}: {emitted:?}");
        assert_eq!(
            fs::read(&lock).unwrap(),
            fs::read(app.join("doom.lock")).unwrap()
        );
        let plan = app.join(format!("plan-{index}.dpm"));
        let planned = command("plan-package")
            .arg(&app)
            .arg(&plan)
            .output()
            .unwrap();
        assert!(planned.status.success(), "case {index}: {planned:?}");
        let checked = command("check")
            .arg("--package-plan")
            .arg(&plan)
            .output()
            .unwrap();
        assert!(checked.status.success(), "case {index}: {checked:?}");
    }

    for (index, extra) in [
        "[dependencies]\nlib.path = '../lib'\nlib.path = '../lib'\n",
        "[dependencies]\nlib = { path = '../lib' }\n[dependencies.lib]\nversion = '^1'\n",
        "[dependencies.lib]\nregistry = 'lib'\n",
        "[dependencies.lib]\npath = \"../l\\qib\"\n",
    ]
    .into_iter()
    .enumerate()
    {
        fs::write(
            &manifest,
            format!("[package]\nname = 'app'\nentry = 'main.dm'\n{extra}"),
        )
        .unwrap();
        let lock = app.join(format!("invalid-{index}.lock"));
        let rejected = command("lock-package")
            .arg(&app)
            .arg(&lock)
            .output()
            .unwrap();
        assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
        assert!(!lock.exists());
    }
}

#[test]
fn doom_package_cli_locks_checks_and_emits_without_an_intermediate_plan_file() {
    let dir = tempfile::tempdir().unwrap();
    let app = dir.path();
    let manifest = app.join("doom.toml");
    let source = app.join("main.dm");
    let lock = app.join("doom.lock");
    fs::write(
        &manifest,
        "package.name = 'app'\npackage.entry = 'main.dm'\n",
    )
    .unwrap();
    fs::write(&source, "function main(): i32 { return 42; }").unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let package = |args: &[&str]| {
        Command::new(doom)
            .current_dir(app)
            .arg("run")
            .arg(&compiler)
            .args(["--", "pkg"])
            .args(args)
            .output()
            .unwrap()
    };

    let generated = package(&["lock"]);
    assert!(generated.status.success(), "{generated:?}");
    let expected = fs::read(&lock).unwrap();
    let refused = package(&["lock"]);
    assert_eq!(refused.status.code(), Some(3), "{refused:?}");
    assert_eq!(fs::read(&lock).unwrap(), expected);
    for args in [
        &["verify"][..],
        &["check"],
        &["plan", "-o", "app.dpm"],
        &["emit", "-o", "app.dvm"],
        &["emit", "-o", "app.dli", "--kind", "link-ir"],
    ] {
        let response = package(args);
        assert!(response.status.success(), "{args:?}: {response:?}");
    }
    assert_eq!(&fs::read(app.join("app.dpm")).unwrap()[..4], b"DPM\0");
    assert_eq!(&fs::read(app.join("app.dli")).unwrap()[..4], b"DLI\0");
    let run = Command::new(doom)
        .arg("run")
        .arg(app.join("app.dvm"))
        .output()
        .unwrap();
    assert_eq!(run.status.code(), Some(42), "{run:?}");
    let missing_output = package(&["emit", "--kind", "bytecode"]);
    assert_eq!(missing_output.status.code(), Some(1), "{missing_output:?}");
    let duplicate = package(&["emit", "-o", "x.dvm", "-o", "y.dvm"]);
    assert_eq!(duplicate.status.code(), Some(1), "{duplicate:?}");
    assert!(!app.join("x.dvm").exists());

    fs::write(&source, "function main(): i32 { return false; }").unwrap();
    assert!(package(&["verify"]).status.success());
    assert_eq!(package(&["check"]).status.code(), Some(3));
    fs::write(
        &manifest,
        "package.name = 'app'\npackage.entry = 'main.dm'\n# changed\n",
    )
    .unwrap();
    let stale = package(&["emit", "-o", "stale.dvm"]);
    assert_eq!(stale.status.code(), Some(3), "{stale:?}");
    assert!(!app.join("stale.dvm").exists());
    let updated = package(&["lock", "--replace"]);
    assert!(updated.status.success(), "{updated:?}");
    assert_ne!(fs::read(&lock).unwrap(), expected);
    assert!(package(&["verify"]).status.success());
    fs::write(&manifest, "[package]\nname = \"broken\"\n").unwrap();
    let before = fs::read(&lock).unwrap();
    assert_eq!(package(&["lock", "--replace"]).status.code(), Some(3));
    assert_eq!(fs::read(&lock).unwrap(), before);
}
