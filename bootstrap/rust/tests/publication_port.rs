#![cfg(all(
    feature = "native",
    any(
        all(target_os = "macos", target_arch = "aarch64"),
        all(
            target_os = "linux",
            any(target_arch = "x86_64", target_arch = "aarch64")
        )
    )
))]

use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
};

#[test]
fn doom_stages_and_checks_publications_before_the_driver_installs_them() {
    let dir = tempfile::tempdir().unwrap();
    let registry = dir.path().join("registry");
    fs::create_dir(&registry).unwrap();
    let compiler = dir.path().join("doomc");
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let doom = env!("CARGO_BIN_EXE_doom");
    let built = Command::new(doom)
        .arg("build")
        .arg(source)
        .args(["--release", "-o"])
        .arg(&compiler)
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");

    let publish = |package: &Path| {
        let mut command = Command::new(doom);
        command
            .env("DOOM_REGISTRY", &registry)
            .args(["pkg", "publish"])
            .arg(package)
            .arg("--compiler")
            .arg(&compiler)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        command
    };
    let math = dir.path().join("math");
    fs::create_dir_all(math.join("nested")).unwrap();
    fs::create_dir(math.join("target")).unwrap();
    fs::write(math.join("target/ignored.dm"), "@").unwrap();
    fs::write(math.join(".ignored.dm"), "@").unwrap();
    fs::write(math.join("notes.txt"), "not part of the release").unwrap();
    fs::write(
        math.join("doom.toml"),
        "[package]\nname = 'math'\nversion = '1.0.0'\nentry = 'main.dm'\n",
    )
    .unwrap();
    let implementation = "export function answer(): i32 { return 42; }";
    fs::write(math.join("nested/answer.dm"), implementation).unwrap();
    fs::write(
        math.join("main.dm"),
        r#"
        import { answer } from "./nested/answer";
        export function result(): i32 { return answer(); }
    "#,
    )
    .unwrap();

    let first = publish(&math).spawn().unwrap();
    let second = publish(&math).spawn().unwrap();
    let results = [
        first.wait_with_output().unwrap(),
        second.wait_with_output().unwrap(),
    ];
    assert_eq!(
        results
            .iter()
            .filter(|result| result.status.success())
            .count(),
        1,
        "{results:?}"
    );
    let release = registry.join("math/1.0.0");
    assert_eq!(
        fs::read_to_string(release.join("nested/answer.dm")).unwrap(),
        implementation
    );
    for ignored in ["target", ".ignored.dm", "notes.txt", "doom.lock"] {
        assert!(!release.join(ignored).exists(), "{ignored}");
    }

    let app = dir.path().join("app");
    fs::create_dir(&app).unwrap();
    fs::write(app.join("doom.toml"), "[package]\nname = 'app'\nversion = '1.0.0'\nentry = 'main.dm'\n[dependencies.math]\nregistry = 'math'\nversion = '^1'\n").unwrap();
    fs::write(
        app.join("main.dm"),
        r#"import { result } from "pkg/math"; function main(): i32 { return result(); }"#,
    )
    .unwrap();
    let result = publish(&app).output().unwrap();
    assert!(result.status.success(), "{result:?}");
    assert!(registry.join("app/1.0.0/doom.toml").exists());

    fs::write(
        math.join("nested/answer.dm"),
        "export function answer(): i32 { return 77; }",
    )
    .unwrap();
    let duplicate = publish(&math).output().unwrap();
    assert!(!duplicate.status.success(), "{duplicate:?}");
    assert_eq!(
        fs::read_to_string(release.join("nested/answer.dm")).unwrap(),
        implementation
    );

    fs::write(
        app.join("doom.toml"),
        "[package]\nname = 'app'\nversion = '2.0.0'\nentry = 'main.dm'\n",
    )
    .unwrap();
    fs::write(
        app.join("main.dm"),
        "function main(): i32 { return false; }",
    )
    .unwrap();
    let failed = publish(&app).output().unwrap();
    assert!(!failed.status.success(), "{failed:?}");
    assert!(!registry.join("app/2.0.0").exists());
    assert!(!fs::read_dir(registry).unwrap().any(|entry| {
        entry
            .unwrap()
            .file_name()
            .to_string_lossy()
            .starts_with(".publish-")
    }));
}
