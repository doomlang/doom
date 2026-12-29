use std::{
    path::{Path, PathBuf},
    process::Command,
};

struct TestDir(PathBuf);

impl TestDir {
    fn new(name: &str) -> Self {
        let path =
            std::env::temp_dir().join(format!("doom-generics-{name}-{}", std::process::id()));
        std::fs::create_dir(&path).unwrap();
        Self(path)
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn self_hosted_compiler(dir: &Path) -> PathBuf {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let artifact = dir.join("compiler.dvm");
    let result = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "bytecode"])
        .arg(source)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(result.status.success(), "{result:?}");
    artifact
}

#[test]
fn explicit_generic_calls_specialize_and_cache_copyable_types() {
    let dir = TestDir::new("specialization");
    let source = dir.0.join("main.dm");
    let helper = dir.0.join("identity.dm");
    std::fs::write(
        &helper,
        "
        export function identity<T>(value: T): T { const copy: T = value; return copy; }
        export function recur<T>(value: T, depth: i32): T {
            if (depth == 0) { return value; }
            return recur<T>(value, depth - 1);
        }
        export function forward<U>(value: U): U { return recur<U>(value, 4); }",
    )
    .unwrap();
    std::fs::write(
        &source,
        "
        import { identity, forward } from \"./identity\";
        struct Pair { value: i32; flag: bool; }
        function main(): i32 {
            const p = identity<Pair>(Pair { value: 40, flag: true });
            if (identity<bool>(p.flag)) {
                return identity<i32>(p.value) + identity<i32>(forward<i32>(2));
            }
            return identity<i64>(0) as i32;
        }",
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let listing = Command::new(doom)
        .args(["emit", "--kind", "ir"])
        .arg(&source)
        .output()
        .unwrap();
    assert!(listing.status.success(), "{listing:?}");
    assert_eq!(
        String::from_utf8_lossy(&listing.stdout)
            .matches("identity__i32(")
            .count(),
        1
    );
    let artifact = dir.0.join("program.dvm");
    let emitted = Command::new(doom)
        .args(["emit", "--kind", "bytecode"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let result = Command::new(doom)
        .arg("run")
        .arg(artifact)
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
    let compiler = self_hosted_compiler(&dir.0);
    let portable = dir.0.join("self-hosted.dvm");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(compiler)
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&portable)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    let result = Command::new(doom)
        .arg("run")
        .arg(&portable)
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");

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
        for (backend, input) in [("cranelift", &portable), ("llvm", &source)] {
            let executable = dir.0.join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(input)
                .args(["--release", "--backend", backend])
                .arg("-o")
                .arg(&executable)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            let result = Command::new(executable).output().unwrap();
            assert_eq!(result.status.code(), Some(42), "{result:?}");
        }
    }
}

#[test]
fn generic_calls_report_missing_invalid_and_mismatched_arguments() {
    let dir = TestDir::new("diagnostics");
    let source = dir.0.join("invalid.dm");
    let compiler = self_hosted_compiler(&dir.0);
    for (expression, message) in [
        ("id(1)", "requires an explicit type argument"),
        ("id<void>(1)", "must be a copyable scalar or struct"),
        ("id<i32>(true)", "expected i32, found bool"),
        ("other<i32>(1)", "does not accept a type argument"),
    ] {
        std::fs::write(
            &source,
            format!(
                "function id<T>(v: T): T {{ return v; }}
             function other(v: i32): i32 {{ return v; }}
             function main(): i32 {{ return {expression}; }}"
            ),
        )
        .unwrap();
        let result = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("check")
            .arg(&source)
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(1), "{result:?}");
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(message),
            "{result:?}"
        );

        let result = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("run")
            .arg(&compiler)
            .args(["--", "check"])
            .arg(&source)
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(3), "{result:?}");
        assert!(
            String::from_utf8_lossy(&result.stdout)
                .contains("type checking or bytecode lowering failed"),
            "{result:?}"
        );
    }
}
