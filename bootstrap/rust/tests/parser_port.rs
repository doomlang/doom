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
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            ),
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
        "function id<T>(v: T): T { return v; } function f(): i32 { return 1 + (id)<i32>(41); }",
        "function f(a: i32, b: i32, c: i32): bool { return a < b && b > c; }",
        "function f<T(v: T): T { return v; }",
        "function f(): i32 { return call(1,); }",
        "function f(): i32 { let n = 0; n = n = 1; return n; }",
        "function f(): i32 { const n = [1,2,]; return n[0]; }",
        "function f(): i32 { /* never closed",
        "// line\r\n/* block ***/ // tail\nfunction main(): i32 { return 84 / 2; }",
        "/* ok ***/ /* never closed ********",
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

#[test]
fn doom_parser_emits_a_flat_tree_in_pratt_order() {
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/tree.dm");
    let directory = std::env::temp_dir().join(format!("doom-tree-port-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let source = directory.join("sample.dm");
    let output = directory.join("sample.dast");
    let text = "function main(): i32 { return 1 + 2 * 3; }";
    std::fs::write(&source, text).unwrap();
    let run = Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg("run")
        .arg(&compiler)
        .arg("--")
        .arg(&source)
        .arg(&output)
        .output()
        .unwrap();
    assert!(run.status.success(), "{run:?}");
    let bytes = std::fs::read(&output).unwrap();
    assert_eq!(&bytes[..8], b"DAST\x01\0\0\0");
    let (records, remainder) = bytes[8..].as_chunks::<16>();
    assert!(remainder.is_empty());
    let nodes: Vec<[u32; 4]> = records
        .iter()
        .map(|row| {
            std::array::from_fn(|index| {
                u32::from_le_bytes(row[index * 4..index * 4 + 4].try_into().unwrap())
            })
        })
        .collect();
    assert_eq!(
        nodes.iter().map(|row| row[0]).collect::<Vec<_>>(),
        [301, 2, 2, 2, 442, 443, 202, 302, 201, 300]
    );
    let mut roots = Vec::<[u32; 4]>::new();
    for row in nodes {
        let start = roots.len().checked_sub(row[3] as usize).unwrap();
        for child in roots.drain(start..) {
            assert!(row[1] <= child[1] && child[2] <= row[2]);
        }
        roots.push(row);
    }
    assert_eq!(roots, [[300, 0, text.len() as u32, 1]]);
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let cli = env!("CARGO_BIN_EXE_doom");
    let self_hosted = directory.join("tree.dvm");
    let build = Command::new(cli)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&compiler)
        .arg("-o")
        .arg(&self_hosted)
        .arg("--std-ascii")
        .arg(root.join("std/ascii.dm"))
        .output()
        .unwrap();
    assert!(build.status.success(), "{build:?}");
    let self_hosted_output = directory.join("self-hosted.dast");
    let run = Command::new(cli)
        .arg("run")
        .arg(self_hosted)
        .arg("--")
        .arg(&source)
        .arg(&self_hosted_output)
        .output()
        .unwrap();
    assert!(run.status.success(), "{run:?}");
    assert_eq!(std::fs::read(self_hosted_output).unwrap(), bytes);
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn doom_written_compiler_emits_executable_bytecode_for_scalar_programs() {
    use doom_bootstrap::{bytecode, ir, semantic, vm};

    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let directory = std::env::temp_dir().join(format!("doom-emitter-port-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let source = directory.join("sample.dm");
    let compiler_artifact = directory.join("compiler.dvm");
    let cli = env!("CARGO_BIN_EXE_doom");
    let bootstrap = Command::new(cli)
        .args(["emit", "--kind", "bytecode"])
        .arg(&compiler)
        .arg("-o")
        .arg(&compiler_artifact)
        .output()
        .unwrap();
    assert!(bootstrap.status.success(), "{bootstrap:?}");

    let native = if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(
                target_os = "linux",
                any(target_arch = "x86_64", target_arch = "aarch64")
            ),
        )
    )) {
        let path = directory.join("compiler");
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

    for (index, body) in [
        "let x = 1; const data = [x, x = 2]; const view: []i32 = data; return view[0] * 10 + view[1];",
        "const data = [42]; const a: []i32 = data; const b: []i32 = (a); return (b)[0];",
        "const data = [42]; return data[-1];",
        "const data = [42]; const view: []i32 = data; return view[view.length];",
        "return 55;",
        "return 2 + 3 * (4 + 5);",
        "return 36 / 4 - 20 % 3;",
        "return -(2147483648);",
        "return (-7 as i32) * 3;",
        "let x: i32 = 1; const left = x + (x = 2); return 10 * left + x;",
        "let x = 33; let y = 9; x = y = x + y; return x;",
        "const x = -2147483648; return x;",
        "return 2147483647 + 1;",
        "return -2147483648 % -1;",
        "return 1 / 0;",
        "let x = 0; return 1 / x;",
        "let x = 2147483647; return x + 1;",
    ]
    .into_iter()
    .enumerate()
    {
        let artifact = directory.join(format!("compiled-{index}.dvm"));
        std::fs::write(&source, format!("function main(): i32 {{ {body} }}")).unwrap();
        let emit = Command::new(cli)
            .arg("run")
            .arg(&compiler_artifact)
            .arg("--")
            .arg(&source)
            .arg(&artifact)
            .output()
            .unwrap();
        assert!(emit.status.success(), "{body}: {emit:?}");
        let mut sources = Sources::default();
        let source = sources.load(&source).unwrap();
        let reference = ir::lower(&semantic::check(source).unwrap());
        let bytes = std::fs::read(artifact).unwrap();
        if let Some(native) = &native {
            let native_artifact = directory.join(format!("native-compiled-{index}.dvm"));
            let emit = Command::new(native)
                .arg(directory.join("sample.dm"))
                .arg(&native_artifact)
                .output()
                .unwrap();
            assert!(emit.status.success(), "{body}: {emit:?}");
            assert_eq!(std::fs::read(native_artifact).unwrap(), bytes);
        }
        let compiled = bytecode::decode(&bytes).unwrap();
        match (vm::run(&compiled), vm::run(&reference)) {
            (Ok(actual), Ok(expected)) => assert_eq!(actual, expected, "{body}"),
            (Err(vm::RunError::Trap(actual)), Err(vm::RunError::Trap(expected))) => {
                assert_eq!(actual.message, expected.message, "{body}");
            }
            (actual, expected) => panic!("{body}: {actual:?} vs {expected:?}"),
        }
    }

    for (text, status) in [
        (
            "function main(): i32 { let data = [2]; return data[0]; }",
            3,
        ),
        (
            "function main(): i32 { const data = [true]; return data[0]; }",
            3,
        ),
        (
            "function main(): i32 { const data = [1]; let view: []i32 = data; return view[0]; }",
            3,
        ),
        ("function main(): i32 { return call(); }", 3),
        ("function main(): i32 { const x = 1; x = 2; return x; }", 3),
        ("function main(): i32 { let x = 1; return noSuchLocal; }", 3),
        (
            "function main(): i32 { let x = 1; const x = 2; return x; }",
            3,
        ),
        ("function main(): i32 { let x: i64 = true; return 0; }", 3),
        ("function main(): i32 { return 1 }", 2),
    ] {
        let artifact = directory.join("invalid.dvm");
        std::fs::write(&source, text).unwrap();
        let emit = Command::new(cli)
            .arg("run")
            .arg(&compiler_artifact)
            .arg("--")
            .arg(&source)
            .arg(&artifact)
            .output()
            .unwrap();
        assert_eq!(emit.status.code(), Some(status), "{emit:?}");
        assert!(!artifact.exists());
    }
    for (index, (text, status)) in [
        ("export function main(): i32 { return 42; }", 0),
        ("function main(): i32 { return combine(4, 2); } function combine(a: i32, b: i32): i32 { return a * 10 + b; }", 0),
        ("function main(): i32 { return fib(9) + 8; } function fib(n: i64): i32 { if (n <= 1) { return n as i32; } return fib(n - 1) + fib(n - 2); }", 0),
        ("function main(): i32 { let n = 0; while (n < 42) { n = n + 1; } return n; }", 0),
        ("function main(): i32 { let n = 40; { let n = 1; n = 99; } if (false && (1 / 0 == 0)) { return 0; } else if (true || (1 / 0 == 0)) { return n + 2; } else { return 0; } }", 0),
        ("function main(): i32 { if (1) { return 42; } return 0; }", 3),
        ("function main(): i32 { if (true) { return 42; } }", 3),
        ("function main(): i32 { { let private = 42; } return private; }", 3),
        (r#"import { newBuffer, byteLength } from "std/bytes"; function main(): i32 { const original = newBuffer(); const moved = original; return byteLength(original); }"#, 3),
        (r#"import { newBuffer } from "std/bytes"; function main(): i32 { const original = newBuffer(); { const moved = original; } return 0; }"#, 3),
        ("function main(): i32 { return 42; let x: i32 = 0; x = 1; }", 0),
        ("function main(): i32 { return 42; let x: bool = 1; }", 3),
        ("function helper(x: i32): i32 { return x; } function main(): i32 { return helper(42); }", 0),
        ("function noop(): void {} function wide(x: i64): i64 { return x + 1; } function main(): i32 { noop(); return (wide(4294967337) - 4294967296) as i32; }", 0),
        ("function flag(x: i64): bool { return x > 1; } function main(): i32 { const ok: bool = !flag(0); flag(9) == ok; return 42; }", 0),
        ("function min(): i64 { return -9223372036854775808; } function main(): i32 { return (min() - -9223372036854775808) as i32 + 42; }", 0),
        ("function test(x: i64): i64 { return x; } function main(): i32 { const narrow = 0; return test(narrow) as i32; }", 3),
        ("function main(): i32 { const wrong: bool = 1; return 42; }", 3),
        ("function main(): i32 { return helper(); } function helper(x: i32): i32 { return x; }", 3),
        ("function main(): i32 { const helper = 0; return helper(); } function helper(): i32 { return 42; }", 3),
        ("function main(): i32 { return 42; } function main(): i32 { return 0; }", 3),
    ].into_iter().enumerate() {
        let artifact = directory.join(format!("functions-{index}.dvm"));
        std::fs::write(&source, text).unwrap();
        let emit = Command::new(cli).arg("run").arg(&compiler_artifact)
            .arg("--").arg(&source).arg(&artifact).output().unwrap();
        assert_eq!(emit.status.code(), Some(status), "{text}: {emit:?}");
        if status == 0 {
            let program = bytecode::decode(&std::fs::read(artifact).unwrap()).unwrap();
            assert_eq!(vm::run(&program).unwrap(), 42);
        } else {
            assert!(!artifact.exists());
        }
    }
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn doom_compiler_resolves_named_exports_and_deduplicates_modules() {
    use doom_bootstrap::{bytecode, vm};
    let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
    let directory = std::env::temp_dir().join(format!("doom-module-port-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let source = directory.join("main.dm");
    let artifact = directory.join("module.dvm");
    std::fs::write(directory.join("shared.dm"), "export function one(): i32 { return 1; } export function two(): i32 { return 2; } function hidden(): i32 { return 0; }").unwrap();
    std::fs::write(
        directory.join("other.dm"),
        r#"import { one } from "./shared"; export function base(): i32 { return 39 + one(); }"#,
    )
    .unwrap();
    let cli = env!("CARGO_BIN_EXE_doom");
    let emit = |text| {
        std::fs::write(&source, text).unwrap();
        Command::new(cli)
            .arg("run")
            .arg(&compiler)
            .arg("--")
            .arg(&source)
            .arg(&artifact)
            .output()
            .unwrap()
    };
    let result = emit(
        r#"import { two } from "././shared.dm"; import { base } from "./other.dm"; function main(): i32 { return base() + two(); }"#,
    );
    assert!(result.status.success(), "{result:?}");
    let program = bytecode::decode(&std::fs::read(&artifact).unwrap()).unwrap();
    assert_eq!(
        program
            .dump()
            .lines()
            .filter(|line| line.starts_with("function "))
            .count(),
        5
    );
    assert_eq!(vm::run(&program).unwrap(), 42);
    std::fs::remove_file(&artifact).unwrap();
    std::fs::write(
        directory.join("cycle.dm"),
        r#"import { main } from "./main.dm"; export function looped(): i32 { return 0; }"#,
    )
    .unwrap();

    for text in [
        r#"import { hidden } from "./shared.dm"; function main(): i32 { return hidden(); }"#,
        r#"import { one } from "./shared.dm"; import { one } from "././shared"; function main(): i32 { return one(); }"#,
        r#"import { looped } from "./cycle"; export function main(): i32 { return looped(); }"#,
        r#"import { base } from "./other.dm"; function main(): i32 { return one(); }"#,
    ] {
        let result = emit(text);
        assert_eq!(result.status.code(), Some(3), "{text}: {result:?}");
        assert!(!artifact.exists());
    }
    for name in ["structs.dm", "struct_modules/main.dm"] {
        let example = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../examples")
            .join(name);
        let result = Command::new(cli)
            .arg("run")
            .arg(&compiler)
            .arg("--")
            .arg(example)
            .arg(&artifact)
            .output()
            .unwrap();
        assert!(result.status.success(), "{name}: {result:?}");
        let program = bytecode::decode(&std::fs::read(&artifact).unwrap()).unwrap();
        assert_eq!(vm::run(&program).unwrap(), 42);
        std::fs::remove_file(&artifact).unwrap();
    }
    std::fs::remove_dir_all(directory).unwrap();
}
