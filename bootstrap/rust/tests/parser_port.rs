use std::{path::Path, process::Command};

use doom_bootstrap::{parser::parse, source::Sources};

#[test]
fn doom_parser_and_rust_parser_agree_on_bootstrap_grammar() {
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/main.dm");
    let directory = std::env::temp_dir().join(format!("doom-parser-port-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let source_path = directory.join("sample.dm");
    let artifact = directory.join("parser.dvm");
    let cli = env!("CARGO_BIN_EXE_doom");
    let emit = Command::new(cli)
        .args(["emit", "--kind", "bytecode"])
        .arg(&compiler)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(emit.status.success(), "{emit:?}");

    let native = if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(target_os = "linux", target_arch = "x86_64"),
        )
    )) {
        let path = directory.join("parser");
        let build = Command::new(cli)
            .arg("build")
            .arg(&compiler)
            .arg("-o")
            .arg(&path)
            .output()
            .unwrap();
        assert!(build.status.success(), "{build:?}");
        Some(path)
    } else {
        None
    };

    let inputs = [
        include_str!("../../../examples/fibonacci.dm"),
        include_str!("../../../examples/structs.dm"),
        include_str!("../../../examples/slices.dm"),
        include_str!("../../../examples/runtime_paths.dm"),
        include_str!("../../../compiler/frontend/tokens.dm"),
        include_str!("../../../compiler/frontend/parser.dm"),
        include_str!("../../../compiler/main.dm"),
        include_str!("fixtures/c_round_trip.dm"),
        "// ö 🧪
function f(): i32 { return 0; }",
        "",
        "function f(): i32 { return 1 }",
        "function f(): i32 { if (true) { return 1; } else if (false) { return 2; } }",
        "function f(): i32 { return (1 + 2 * 3 as i32); }",
        "function f(): i32 { return 18446744073709551615; }",
        "function f(): i32 { return 18446744073709551616; }",
        "function f(): i32 { return call(1,); }",
        "function f(): i32 { let n = 0; n = n = 1; return n; }",
        "function f(): i32 { const n = [1,2,]; return n[0]; }",
        "function f(): i32 { /* never closed",
        "function f(interface: i32): i32 { return 1; }",
        "function implements(): void {}",
        "extern \"other\" { function f(): i32; }",
        "import {} from \"./util.dm\";",
    ];
    for (index, input) in inputs.into_iter().enumerate() {
        let report = directory.join(format!("report-{index}"));
        std::fs::write(&source_path, input).unwrap();
        let mut sources = Sources::default();
        let source = sources.load(&source_path).unwrap();
        let expected = parse(source);
        let result = Command::new(cli)
            .arg("run")
            .arg(if index % 2 == 0 { &compiler } else { &artifact })
            .arg("--")
            .arg(&source_path)
            .arg(&report)
            .output()
            .unwrap();
        assert_eq!(
            result.status.code(),
            Some(if expected.is_ok() { 0 } else { 2 }),
            "case {index}: {result:?}"
        );
        let offset = i32::from_le_bytes(std::fs::read(report).unwrap().try_into().unwrap());
        if let Some(native) = &native {
            let native_report = directory.join(format!("native-{index}"));
            let native = Command::new(native)
                .arg(&source_path)
                .arg(&native_report)
                .output()
                .unwrap();
            assert_eq!(native.status.code(), result.status.code(), "{native:?}");
            assert_eq!(std::fs::read(native_report).unwrap(), offset.to_le_bytes());
        }
        match expected {
            Ok(_) => assert_eq!(offset, input.len() as i32, "case {index}"),
            Err(errors) => assert_eq!(offset, -(errors[0].span.start as i32) - 1, "case {index}"),
        }
    }

    for (index, bad) in [
        &b"// \xff"[..],
        &b"// \xc0\x80"[..],
        &b"// \xed\xa0\x80"[..],
        &b"// \xf4\x90\x80\x80"[..],
        &b"// \xf0\x9f"[..],
    ]
    .into_iter()
    .enumerate()
    {
        let report = directory.join(format!("utf8-{index}"));
        std::fs::write(&source_path, bad).unwrap();
        let result = Command::new(cli)
            .arg("run")
            .arg(&artifact)
            .arg("--")
            .arg(&source_path)
            .arg(&report)
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(2), "{result:?}");
        assert_eq!(std::fs::read(report).unwrap(), (-4i32).to_le_bytes());
    }

    std::fs::remove_dir_all(directory).unwrap();
}
