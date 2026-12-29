use std::{
    fs,
    path::Path,
    process::{Command, Output},
};

fn pkg(action: &str, root: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["pkg", action])
        .arg(root)
        .output()
        .unwrap()
}

fn self_hosted_package(plan: &Path) -> Command {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let mut command = Command::new(env!("CARGO_BIN_EXE_doom"));
    command
        .arg("run")
        .arg(source)
        .args(["--", "check", "--package-plan"])
        .arg(plan);
    command
}

fn emit_self_hosted_package(plan: &Path, output: &Path) -> Output {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(source)
        .args(["--", "emit", "--package-plan"])
        .arg(plan)
        .arg("-o")
        .arg(output)
        .output()
        .unwrap()
}

fn package(root: &Path, name: &str, dependencies: &str, source: &str) {
    fs::create_dir_all(root).unwrap();
    fs::write(
        root.join("doom.toml"),
        format!(
            "[package]\nname = \"{name}\"\nentry = \"main.dm\"\n[dependencies]\n{dependencies}"
        ),
    )
    .unwrap();
    fs::write(root.join("main.dm"), source).unwrap();
}

#[test]
fn locks_and_runs_transitive_packages_from_their_own_alias_tables() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path().join("app");
    let math = directory.path().join("math");
    let base = directory.path().join("base");
    package(
        &app,
        "app",
        "math = { path = \"../math\" }\n",
        r#"import { answer } from "pkg/math"; function main(): i32 { return answer(); }"#,
    );
    package(
        &math,
        "math",
        "base = { path = \"../base\" }\n",
        r#"import { base } from "pkg/base"; export function answer(): i32 { return base() + 2; }"#,
    );
    package(
        &base,
        "base",
        "",
        "export function base(): i32 { return 40; }",
    );
    let missing = pkg("check", &app);
    assert!(!missing.status.success(), "{missing:?}");
    assert!(String::from_utf8_lossy(&missing.stderr).contains("doom pkg lock"));

    let plan = |output: &Path| {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .args(["pkg", "plan"])
            .arg(&app)
            .arg("-o")
            .arg(output)
            .output()
            .unwrap()
    };
    let first = directory.path().join("first.dpm");
    let second = directory.path().join("second.dpm");
    assert!(!plan(&first).status.success());
    assert!(!first.exists());

    let lock = app.join("doom.lock");
    let result = pkg("lock", &app);
    assert!(result.status.success(), "{result:?}");
    let locked = fs::read_to_string(&lock).unwrap();
    let metadata: toml::Value = locked.parse().unwrap();
    assert_eq!(metadata["package"].as_array().unwrap().len(), 3);
    assert!(!locked.contains(directory.path().to_str().unwrap()));
    assert!(pkg("lock", &app).status.success());
    assert_eq!(fs::read_to_string(&lock).unwrap(), locked);
    assert!(pkg("check", &app).status.success());
    assert_eq!(pkg("run", &app).status.code(), Some(42));
    let created = plan(&first);
    assert!(created.status.success(), "{created:?}");
    let created = plan(&second);
    assert!(created.status.success(), "{created:?}");
    let first_bytes = fs::read(&first).unwrap();
    assert_eq!(&first_bytes[..12], b"DPM\0\x01\0\0\0\x03\0\0\0");
    assert_eq!(first_bytes, fs::read(&second).unwrap());
    let portable = directory.path().join("self-hosted.dvm");
    let emitted = emit_self_hosted_package(&first, &portable);
    assert!(emitted.status.success(), "{emitted:?}");
    let evaluated = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(portable)
        .output()
        .unwrap();
    assert_eq!(evaluated.status.code(), Some(42), "{evaluated:?}");

    let invalid_plan = directory.path().join("invalid.dpm");
    let mut invalid = first_bytes;
    invalid[12..16].copy_from_slice(&u32::MAX.to_le_bytes());
    fs::write(&invalid_plan, invalid).unwrap();
    let rejected = self_hosted_package(&invalid_plan).output().unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(
        String::from_utf8_lossy(&rejected.stdout).contains("invalid or unreadable package plan")
    );

    fs::write(
        base.join("main.dm"),
        "export function base(): i32 { return 41; }",
    )
    .unwrap();
    assert_eq!(pkg("run", &app).status.code(), Some(43));
    let manifest = base.join("doom.toml");
    let edited = fs::read_to_string(&manifest)
        .unwrap()
        .replace("\"base\"", "\"foundation\"");
    fs::write(manifest, edited).unwrap();
    let stale = pkg("check", &app);
    assert!(
        String::from_utf8_lossy(&stale.stderr).contains("stale or invalid lockfile"),
        "{stale:?}"
    );
    let stale_plan = directory.path().join("stale.dpm");
    let failed = plan(&stale_plan);
    assert!(
        String::from_utf8_lossy(&failed.stderr).contains("stale or invalid lockfile"),
        "{failed:?}"
    );
    assert!(!stale_plan.exists());
    assert_eq!(fs::read_to_string(&lock).unwrap(), locked);
    assert!(pkg("lock", &app).status.success());
    assert_eq!(pkg("run", &app).status.code(), Some(43));

    fs::write(
        app.join("main.dm"),
        r#"import { base } from "pkg/base"; function main(): i32 { return base(); }"#,
    )
    .unwrap();
    let private = pkg("check", &app);
    assert!(
        String::from_utf8_lossy(&private.stderr).contains("not declared"),
        "{private:?}"
    );
    let scoped = self_hosted_package(&first).output().unwrap();
    assert_eq!(scoped.status.code(), Some(3), "{scoped:?}");
    assert!(String::from_utf8_lossy(&scoped.stdout).contains("not declared in this scope"));

    fs::write(
        app.join("main.dm"),
        r#"import { answer } from "../math/main"; function main(): i32 { return answer(); }"#,
    )
    .unwrap();
    let crossed = self_hosted_package(&first).output().unwrap();
    assert_eq!(crossed.status.code(), Some(3), "{crossed:?}");
    assert!(String::from_utf8_lossy(&crossed.stdout).contains("outside the importing package"));

    #[cfg(unix)]
    {
        std::os::unix::fs::symlink(math.join("main.dm"), app.join("shortcut.dm")).unwrap();
        fs::write(
            app.join("main.dm"),
            r#"import { answer } from "./shortcut"; function main(): i32 { return answer(); }"#,
        )
        .unwrap();
        let crossed = self_hosted_package(&first).output().unwrap();
        assert_eq!(crossed.status.code(), Some(3), "{crossed:?}");
        assert!(String::from_utf8_lossy(&crossed.stdout).contains("outside the importing package"));
    }
}

#[test]
fn rejects_package_cycles_and_relative_imports_across_packages() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path().join("app");
    let lib = directory.path().join("lib");
    package(
        &app,
        "app",
        "lib = { path = \"../lib\" }\n",
        r#"import { f } from "../lib/main.dm"; function main(): i32 { return f(); }"#,
    );
    package(
        &lib,
        "lib",
        "app = { path = \"../app\" }\n",
        "export function f(): i32 { return 1; }",
    );
    let cycle = pkg("lock", &app);
    assert!(
        String::from_utf8_lossy(&cycle.stderr).contains("cyclic package dependency"),
        "{cycle:?}"
    );
    assert!(!app.join("doom.lock").exists());
    package(&lib, "lib", "", "export function f(): i32 { return 1; }");
    assert!(pkg("lock", &app).status.success());
    let escaped = pkg("check", &app);
    assert!(
        String::from_utf8_lossy(&escaped.stderr).contains("crosses a package boundary"),
        "{escaped:?}"
    );
}

#[test]
fn emits_portable_bytecode_from_a_locked_package() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path();
    package(app, "app", "", "function main(): i32 { return 42; }");
    let output = app.join("app.dvm");
    let emit = || {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .args(["pkg", "emit"])
            .arg(app)
            .arg("-o")
            .arg(&output)
            .output()
            .unwrap()
    };
    assert!(!emit().status.success());
    assert!(!output.exists());
    assert!(pkg("lock", app).status.success());
    let emitted = emit();
    assert!(emitted.status.success(), "{emitted:?}");
    let original = fs::read(&output).unwrap();
    assert!(!emit().status.success());
    assert_eq!(fs::read(&output).unwrap(), original);
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(output)
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
}

#[cfg(all(
    feature = "native",
    any(
        all(target_os = "macos", target_arch = "aarch64"),
        all(
            target_os = "linux",
            any(target_arch = "x86_64", target_arch = "aarch64")
        )
    )
))]
#[test]
fn builds_locked_packages_with_both_native_backends() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path().join("app");
    let lib = directory.path().join("lib");
    package(
        &app,
        "app",
        "math = { path = \"../lib\" }\n",
        r#"import { answer } from "pkg/math"; function main(): i32 { return answer(); }"#,
    );
    package(
        &lib,
        "math",
        "",
        r#"export extern "C" function answer(): i32 { return 42; }"#,
    );

    let build = |backend: &str, output: &Path| {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .current_dir(&app)
            .args(["pkg", "build", "--release", "--backend", backend, "-o"])
            .arg(output)
            .output()
            .unwrap()
    };
    let compiler_path = directory.path().join("doomc");
    let compiler_source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let compiler_build = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("build")
        .arg(compiler_source)
        .args(["--release", "-o"])
        .arg(&compiler_path)
        .output()
        .unwrap();
    assert!(compiler_build.status.success(), "{compiler_build:?}");
    let output = directory.path().join("early");
    assert!(!build("cranelift", &output).status.success());
    assert!(!output.exists());
    assert!(pkg("lock", &app).status.success());
    let plan = directory.path().join("app.dpm");
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["pkg", "plan"])
        .arg(&app)
        .arg("-o")
        .arg(&plan)
        .output()
        .unwrap();
    assert!(result.status.success(), "{result:?}");
    let link_ir = directory.path().join("app.dli");
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(compiler)
        .args(["--", "emit", "--kind", "link-ir", "--package-plan"])
        .arg(&plan)
        .arg("-o")
        .arg(&link_ir)
        .output()
        .unwrap();
    assert!(result.status.success(), "{result:?}");
    for backend in ["cranelift", "llvm"] {
        let output = directory.path().join(backend);
        let result = build(backend, &output);
        assert!(result.status.success(), "{result:?}");
        assert_eq!(Command::new(output).status().unwrap().code(), Some(42));

        let output = directory.path().join(format!("{backend}-self-hosted"));
        let result = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("build")
            .arg(&link_ir)
            .args(["--release", "--backend", backend, "-o"])
            .arg(&output)
            .output()
            .unwrap();
        assert!(result.status.success(), "{result:?}");
        assert_eq!(Command::new(output).status().unwrap().code(), Some(42));
        let bridged = directory.path().join(format!("{backend}-bridge"));
        let result = Command::new(env!("CARGO_BIN_EXE_doom"))
            .args(["pkg", "build"])
            .arg(&app)
            .arg("--compiler")
            .arg(&compiler_path)
            .args(["--backend", backend, "-o"])
            .arg(&bridged)
            .output()
            .unwrap();
        assert!(result.status.success(), "{result:?}");
        assert_eq!(Command::new(bridged).status().unwrap().code(), Some(42));
    }
}

fn versioned(root: &Path, version: &str, value: u8) {
    package(
        root,
        "math",
        "",
        &format!("export function answer(): i32 {{ return {value}; }}"),
    );
    let path = root.join("doom.toml");
    let manifest = fs::read_to_string(&path).unwrap();
    fs::write(
        path,
        manifest.replace("[package]", &format!("[package]\nversion = \"{version}\"")),
    )
    .unwrap();
}

#[test]
fn selects_matching_local_versions_and_honors_the_lock() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path().join("app");
    let versions = directory.path().join("versions");
    package(
        &app,
        "app",
        "math = { versions = \"../versions\", version = \"^1.0\" }\n",
        r#"import { answer } from "pkg/math"; function main(): i32 { return answer(); }"#,
    );
    versioned(&versions.join("1.2.0"), "1.2.0", 42);
    versioned(&versions.join("1.1.0"), "1.1.0", 41);
    versioned(&versions.join("2.0.0"), "2.0.0", 90);
    versioned(&versions.join("1.9.0-beta.1"), "1.9.0-beta.1", 88);
    let result = pkg("lock", &app);
    assert!(result.status.success(), "{result:?}");
    let lock = app.join("doom.lock");
    let pinned = fs::read_to_string(&lock).unwrap();
    assert!(pinned.contains("version = \"1.2.0\""), "{pinned}");
    assert_eq!(pkg("run", &app).status.code(), Some(42));
    versioned(&versions.join("1.3.0"), "1.3.0", 43);
    assert_eq!(pkg("run", &app).status.code(), Some(42));
    assert_eq!(fs::read_to_string(&lock).unwrap(), pinned);
    fs::remove_dir_all(versions.join("1.2.0")).unwrap();
    assert!(!pkg("run", &app).status.success());
    assert_eq!(fs::read_to_string(&lock).unwrap(), pinned);
    assert!(pkg("lock", &app).status.success());
    assert_eq!(pkg("run", &app).status.code(), Some(43));
}

#[test]
fn checks_exact_path_requirements_and_reports_unsatisfied_ranges() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path().join("app");
    let versions = directory.path().join("versions");
    versioned(&versions.join("1.2.0"), "1.2.0", 42);
    for (dependency, diagnostic) in [
        (
            "math = { path = \"../versions/1.2.0\", version = \"=1.1.0\" }",
            "expected =1.1.0",
        ),
        (
            "math = { versions = \"../versions\", version = \"^2\" }",
            "no local package version matches",
        ),
    ] {
        package(
            &app,
            "app",
            dependency,
            "function main(): i32 { return 0; }",
        );
        let failure = pkg("lock", &app);
        assert!(
            String::from_utf8_lossy(&failure.stderr).contains(diagnostic),
            "{failure:?}"
        );
        assert!(!app.join("doom.lock").exists());
    }
    package(
        &app,
        "app",
        "math = { path = \"../versions/1.2.0\", version = \"=1.2.0\" }",
        r#"import { answer } from "pkg/math"; function main(): i32 { return answer(); }"#,
    );
    assert!(pkg("lock", &app).status.success());
    assert_eq!(pkg("run", &app).status.code(), Some(42));
}

fn registry_command(registry: &Path, action: &str, root: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_doom"))
        .env("DOOM_REGISTRY", registry)
        .args(["pkg", action])
        .arg(root)
        .output()
        .unwrap()
}

#[test]
fn locks_registry_versions_and_rejects_modified_release_sources() {
    let directory = tempfile::tempdir().unwrap();
    let app = directory.path().join("app");
    let registry = directory.path().join("registry");
    let math = registry.join("math/1.2.0");
    versioned(&math, "1.2.0", 42);
    package(
        &app,
        "app",
        "math = { registry = \"math\", version = \"^1\" }",
        r#"import { answer } from "pkg/math"; function main(): i32 { return answer(); }"#,
    );

    let result = registry_command(&registry, "lock", &app);
    assert!(result.status.success(), "{result:?}");
    let lock = fs::read_to_string(app.join("doom.lock")).unwrap();
    assert!(lock.contains("release_sha256"));
    assert_eq!(
        registry_command(&registry, "run", &app).status.code(),
        Some(42)
    );
    versioned(&registry.join("math/1.3.0"), "1.3.0", 43);
    assert_eq!(
        registry_command(&registry, "run", &app).status.code(),
        Some(42)
    );

    let plan = directory.path().join("registry.dpm");
    let generated = Command::new(env!("CARGO_BIN_EXE_doom"))
        .env("DOOM_REGISTRY", &registry)
        .args(["pkg", "plan"])
        .arg(&app)
        .arg("-o")
        .arg(&plan)
        .output()
        .unwrap();
    assert!(generated.status.success(), "{generated:?}");
    let portable = directory.path().join("registry.dvm");
    let emitted = emit_self_hosted_package(&plan, &portable);
    assert!(emitted.status.success(), "{emitted:?}");
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(portable)
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");

    fs::write(
        math.join("injected.dm"),
        "export function f(): i32 { return 7; }",
    )
    .unwrap();
    fs::write(
        math.join("main.dm"),
        r#"import { f } from "./injected"; export function answer(): i32 { return f(); }"#,
    )
    .unwrap();
    let rejected = self_hosted_package(&plan).output().unwrap();
    assert_eq!(rejected.status.code(), Some(3), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stdout).contains("release file set"));
    fs::write(
        math.join("main.dm"),
        "export function answer(): i32 { return 7; }",
    )
    .unwrap();
    let rejected = registry_command(&registry, "run", &app);
    assert!(!rejected.status.success(), "{rejected:?}");
    assert!(String::from_utf8_lossy(&rejected.stderr).contains("stale or invalid lockfile"));
    assert_eq!(fs::read_to_string(app.join("doom.lock")).unwrap(), lock);
}

#[test]
fn publishes_checked_snapshots_and_preserves_existing_versions() {
    let directory = tempfile::tempdir().unwrap();
    let registry = directory.path().join("registry");
    fs::create_dir(&registry).unwrap();
    let source = directory.path().join("math");
    versioned(&source, "1.2.0", 42);
    fs::write(source.join("private.txt"), "not part of the release").unwrap();
    let published = registry_command(&registry, "publish", &source);
    assert!(published.status.success(), "{published:?}");
    let release = registry.join("math/1.2.0");
    assert!(!release.join("private.txt").exists());
    let original = fs::read(release.join("main.dm")).unwrap();
    fs::write(
        source.join("main.dm"),
        "export function answer(): i32 { return 7; }",
    )
    .unwrap();
    let duplicate = registry_command(&registry, "publish", &source);
    assert!(
        String::from_utf8_lossy(&duplicate.stderr).contains("already published"),
        "{duplicate:?}"
    );
    assert_eq!(fs::read(release.join("main.dm")).unwrap(), original);

    let consumer = directory.path().join("consumer");
    package(
        &consumer,
        "consumer",
        "lib = { registry = \"math\", version = \"^1\" }",
        r#"import { answer } from "pkg/lib"; function main(): i32 { return answer(); }"#,
    );
    assert!(
        registry_command(&registry, "lock", &consumer)
            .status
            .success()
    );
    assert_eq!(
        registry_command(&registry, "run", &consumer).status.code(),
        Some(42)
    );

    versioned(&source, "1.3.0", 43);
    fs::write(
        source.join("main.dm"),
        "export function answer(): i32 { return false; }",
    )
    .unwrap();
    let invalid = registry_command(&registry, "publish", &source);
    assert!(
        String::from_utf8_lossy(&invalid.stderr).contains("expected i32"),
        "{invalid:?}"
    );
    assert!(!registry.join("math/1.3.0").exists());
    assert_eq!(fs::read_dir(registry.join("math")).unwrap().count(), 1);
}

#[test]
fn concurrent_publishers_install_one_complete_release() {
    let dir = tempfile::tempdir().unwrap();
    let registry = dir.path().join("registry");
    fs::create_dir(&registry).unwrap();
    let left = dir.path().join("left");
    let right = dir.path().join("right");
    versioned(&left, "1.0.0", 42);
    versioned(&right, "1.0.0", 43);
    let publish = |source: &Path| {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .env("DOOM_REGISTRY", &registry)
            .args(["pkg", "publish"])
            .arg(source)
            .stderr(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .spawn()
            .unwrap()
    };
    let a = publish(&left);
    let b = publish(&right);
    let a = a.wait_with_output().unwrap();
    let b = b.wait_with_output().unwrap();
    assert_ne!(a.status.success(), b.status.success(), "{a:?} {b:?}");
    assert_eq!(fs::read_dir(registry.join("math")).unwrap().count(), 1);
    let source = if a.status.success() { left } else { right };
    let release = registry.join("math/1.0.0");
    for name in ["doom.toml", "main.dm"] {
        assert_eq!(
            fs::read(release.join(name)).unwrap(),
            fs::read(source.join(name)).unwrap()
        );
    }
}
