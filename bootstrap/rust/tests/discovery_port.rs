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
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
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

#[test]
fn doom_verifies_the_bootstrap_registry_checksum() {
    let dir = tempfile::tempdir().unwrap();
    let registry = dir.path().join("registry");
    let release = registry.join("math/1.0.0");
    let app = dir.path().join("app-\"é");
    std::fs::create_dir_all(release.join("leaf")).unwrap();
    std::fs::create_dir(&app).unwrap();
    std::fs::write(app.join("doom.toml"), "[package]\nname = \"app\"\nentry = \"main.dm\"\n[dependencies]\nmath = { registry = \"math\", version = \"^1\" }\n").unwrap();
    std::fs::write(app.join("main.dm"), "function main(): i32 { return 0; }").unwrap();
    std::fs::write(
        release.join("doom.toml"),
        "[package]\nname = \"math\"\nversion = \"1.0.0\"\nentry = \"main.dm\"\n",
    )
    .unwrap();
    for file in ["main.dm", "leaf/extra.dm", "leaf.dm", "leaf-extra.dm"] {
        std::fs::write(
            release.join(file),
            "export function value(): i32 { return 42; }",
        )
        .unwrap();
    }
    for name in ["large-a.dm", "large-b.dm"] {
        std::fs::write(release.join(name), vec![b' '; 600_000]).unwrap();
    }
    let doom = env!("CARGO_BIN_EXE_doom");
    let result = Command::new(doom)
        .env("DOOM_REGISTRY", &registry)
        .args(["pkg", "lock"])
        .arg(&app)
        .output()
        .unwrap();
    assert!(result.status.success(), "{result:?}");
    let lock: toml::Value =
        toml::from_str(&std::fs::read_to_string(app.join("doom.lock")).unwrap()).unwrap();
    let digest = lock["package"][1]["release_sha256"].as_str().unwrap();
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let generated = app.join("ported.lock");
    let written = Command::new(doom)
        .arg("run")
        .arg(&source)
        .args(["--", "lock-package"])
        .arg(&app)
        .arg(&generated)
        .arg(&registry)
        .output()
        .unwrap();
    assert!(written.status.success(), "{written:?}");
    assert_eq!(
        std::fs::read_to_string(&generated).unwrap(),
        std::fs::read_to_string(app.join("doom.lock")).unwrap()
    );
    let refused = Command::new(doom)
        .arg("run")
        .arg(&source)
        .args(["--", "lock-package"])
        .arg(&app)
        .arg(&generated)
        .arg(&registry)
        .output()
        .unwrap();
    assert_eq!(refused.status.code(), Some(3), "{refused:?}");
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            )
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let path = dir.path().join(format!("registry-{backend}"));
            let built = Command::new(doom)
                .arg("build")
                .arg(&source)
                .args(["--backend", backend, "-o"])
                .arg(&path)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            let result = Command::new(path)
                .arg("verify-registry")
                .arg(&release)
                .arg(digest)
                .output()
                .unwrap();
            assert!(result.status.success(), "{result:?}");
        }
    }
    let graph = || {
        Command::new(doom)
            .arg("run")
            .arg(&source)
            .args(["--", "pkg", "graph"])
            .arg(&app)
            .arg("--registry")
            .arg(&registry)
            .output()
            .unwrap()
    };
    let report = graph();
    assert!(report.status.success(), "{report:?}");
    assert_eq!(report.stdout, graph().stdout);
    let canonical = std::fs::canonicalize(&release).unwrap();
    let files = [
        "doom.toml",
        "large-a.dm",
        "large-b.dm",
        "leaf/extra.dm",
        "leaf-extra.dm",
        "leaf.dm",
        "main.dm",
    ]
    .map(|file| canonical.join(file));
    let app_root = std::fs::canonicalize(&app).unwrap();
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&report.stdout).unwrap(),
        serde_json::json!({
            "packages": [
                {
                    "root": app_root,
                    "entry": app_root.join("main.dm"),
                    "imports": {"math": 1},
                    "registryFiles": [],
                },
                {
                    "root": canonical,
                    "entry": canonical.join("main.dm"),
                    "imports": {},
                    "registryFiles": files,
                }
            ]
        })
    );

    let plan = app.join("registry.dpm");
    let make_plan = |output: &Path| {
        Command::new(doom)
            .arg("run")
            .arg(&source)
            .args(["--", "plan-package"])
            .arg(&app)
            .arg(output)
            .arg(&registry)
            .output()
            .unwrap()
    };
    let planned = make_plan(&plan);
    assert!(planned.status.success(), "{planned:?}");
    let portable = dir.path().join("registry.dvm");
    std::fs::write(
        app.join("main.dm"),
        r#"import { value } from "pkg/math"; function main(): i32 { return value(); }"#,
    )
    .unwrap();
    let built = Command::new(doom)
        .arg("run")
        .arg(&source)
        .args(["--fuel", "150000000", "--", "emit", "--package-plan"])
        .arg(&plan)
        .arg("-o")
        .arg(&portable)
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");
    assert_eq!(
        Command::new(doom)
            .arg("run")
            .arg(portable)
            .status()
            .unwrap()
            .code(),
        Some(42)
    );
    let verify = || {
        Command::new(doom)
            .arg("run")
            .arg(&source)
            .args(["--", "verify-registry"])
            .arg(&release)
            .arg(digest)
            .output()
            .unwrap()
    };
    let result = verify();
    assert!(result.status.success(), "{result:?}");
    std::fs::write(release.join("leaf/extra.dm"), "changed").unwrap();
    let result = verify();
    assert_eq!(result.status.code(), Some(3), "{result:?}");
    let rejected_graph = graph();
    assert_eq!(rejected_graph.status.code(), Some(3), "{rejected_graph:?}");
    assert!(serde_json::from_slice::<serde_json::Value>(&rejected_graph.stdout).is_err());
    let stale = app.join("stale.dpm");
    let rejected = make_plan(&stale);
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(!stale.exists());
}

#[test]
fn doom_locks_versioned_and_transitive_local_dependencies() {
    let dir = tempfile::tempdir().unwrap();
    let app = dir.path().join("app");
    let local = dir.path().join("local");
    let versions = dir.path().join("versions");
    for (path, body) in [
        (
            app.clone(),
            "[package]\nname = \"app\"\nentry = \"main.dm\"\n[dependencies]\nversions = { versions = \"../versions\", version = \"^1\" }\nlocal = { path = \"../local\" }\n",
        ),
        (
            local.clone(),
            "[package]\nname = \"local\"\nentry = \"main.dm\"\n[dependencies]\nversions = { path = \"../versions/1.1.0\", version = \"=1.1.0\" }\n",
        ),
        (
            versions.join("1.0.0"),
            "[package]\nname = \"versions\"\nentry = \"main.dm\"\nversion = \"1.0.0\"\n",
        ),
        (
            versions.join("1.1.0"),
            "[package]\nname = \"versions\"\nentry = \"main.dm\"\nversion = \"1.1.0\"\n",
        ),
    ] {
        std::fs::create_dir_all(&path).unwrap();
        std::fs::write(path.join("doom.toml"), body).unwrap();
        std::fs::write(path.join("main.dm"), "function main(): i32 { return 0; }").unwrap();
    }
    let doom = env!("CARGO_BIN_EXE_doom");
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let expected = Command::new(doom)
        .args(["pkg", "lock"])
        .arg(&app)
        .output()
        .unwrap();
    assert!(expected.status.success(), "{expected:?}");
    let lock = app.join("ported.lock");
    let run = |out: &Path| {
        Command::new(doom)
            .arg("run")
            .arg(&source)
            .args(["--", "lock-package"])
            .arg(&app)
            .arg(out)
            .output()
            .unwrap()
    };
    let generated = run(&lock);
    assert!(generated.status.success(), "{generated:?}");
    assert_eq!(
        std::fs::read_to_string(lock).unwrap(),
        std::fs::read_to_string(app.join("doom.lock")).unwrap()
    );

    let newest = versions.join("1.9.0");
    std::fs::create_dir(&newest).unwrap();
    std::fs::write(
        newest.join("doom.toml"),
        "[package]\nname = \"versions\"\nentry = \"main.dm\"\nversion = \"1.9.0\"\n",
    )
    .unwrap();
    std::fs::write(
        newest.join("main.dm"),
        "export function answer(): i32 { return 99; }",
    )
    .unwrap();
    std::fs::write(
        versions.join("1.1.0/main.dm"),
        "export function answer(): i32 { return 42; }",
    )
    .unwrap();
    std::fs::write(
        app.join("main.dm"),
        r#"import { answer } from "pkg/versions"; function main(): i32 { return answer(); }"#,
    )
    .unwrap();
    let plan = app.join("ported.dpm");
    let planned = Command::new(doom)
        .arg("run")
        .arg(&source)
        .args(["--", "plan-package"])
        .arg(&app)
        .arg(&plan)
        .output()
        .unwrap();
    assert!(planned.status.success(), "{planned:?}");
    let portable = app.join("locked.dvm");
    let built = Command::new(doom)
        .arg("run")
        .arg(&source)
        .args(["--", "emit", "--package-plan"])
        .arg(&plan)
        .arg("-o")
        .arg(&portable)
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");
    assert_eq!(
        Command::new(doom)
            .arg("run")
            .arg(portable)
            .status()
            .unwrap()
            .code(),
        Some(42)
    );

    std::fs::write(local.join("doom.toml"), "[package]\nname = \"local\"\nentry = \"main.dm\"\n[dependencies]\napp = { path = \"../app\" }\n").unwrap();
    let bad = app.join("cycle.lock");
    let failure = run(&bad);
    assert_eq!(failure.status.code(), Some(3), "{failure:?}");
    assert!(!bad.exists());
}
