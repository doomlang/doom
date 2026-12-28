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
