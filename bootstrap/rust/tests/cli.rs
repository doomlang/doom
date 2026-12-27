use std::{
    path::{Path, PathBuf},
    process::{Command, Output},
};

fn fixture(file: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(file)
}

fn doom(command: &str, file: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_doom"))
        .arg(command)
        .arg(file)
        .output()
        .unwrap()
}

#[test]
fn cli_checks_and_runs_programs() {
    let fibonacci = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/fibonacci.dm");
    for bin in [
        env!("CARGO_BIN_EXE_doom"),
        env!("CARGO_BIN_EXE_doomc"),
        env!("CARGO_BIN_EXE_doom-bootstrap"),
    ] {
        assert!(
            Command::new(bin)
                .arg("check")
                .arg(&fibonacci)
                .status()
                .unwrap()
                .success()
        );
    }
    assert_eq!(doom("run", &fibonacci).status.code(), Some(55));
    assert_eq!(
        doom("run", &fixture("arithmetic.dm")).status.code(),
        Some(42)
    );
}

#[test]
fn cli_reports_source_locations_and_unsupported_commands() {
    for (command, file, message) in [
        (
            "check",
            "invalid_name.dm",
            ":2:12: error: unknown local 'missing'",
        ),
        ("check", "invalid_syntax.dm", ":3:1: error: expected ';'"),
        (
            "check",
            "invalid_type.dm",
            ":2:12: error: expected i32, found bool",
        ),
        (
            "run",
            "division_by_zero.dm",
            ":2:12: error: division by zero",
        ),
        ("unknown-command", "arithmetic.dm", "unsupported command"),
    ] {
        let result = doom(command, &fixture(file));
        assert_eq!(result.status.code(), Some(1));
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(message),
            "{result:?}"
        );
    }
}

#[test]
fn cli_emits_and_loads_bytecode() {
    let directory = std::env::temp_dir().join(format!("doom-cli-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let artifact = directory.join("arithmetic.dvm");
    let emit = || {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .args(["emit", "--kind", "bytecode"])
            .arg(fixture("arithmetic.dm"))
            .arg("-o")
            .arg(&artifact)
            .output()
            .unwrap()
    };
    let emitted = emit();
    let ran = doom("run", &artifact);
    let collision = emit();
    std::fs::write(&artifact, b"wrong version").unwrap();
    let malformed = doom("run", &artifact);
    std::fs::remove_file(&artifact).unwrap();
    std::fs::remove_dir(&directory).unwrap();

    assert!(emitted.status.success(), "{emitted:?}");
    assert_eq!(ran.status.code(), Some(42));
    assert_eq!(collision.status.code(), Some(1));
    assert_eq!(malformed.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&malformed.stderr).contains("bytecode magic"));
}

#[test]
fn cli_rejects_malformed_utf8_source() {
    let path = std::env::temp_dir().join(format!("doom-invalid-utf8-{}.dm", std::process::id()));
    std::fs::write(&path, [0xff]).unwrap();
    let result = doom("check", &path);
    std::fs::remove_file(path).unwrap();
    assert_eq!(result.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&result.stderr).contains("utf-8"));
}

#[test]
fn foreign_calls_are_native_only_and_require_unsafe() {
    let mut sources = doom_bootstrap::source::Sources::default();
    let source = sources
        .add(
            Path::new("safe.dm"),
            r#"
        extern "C" { function callee(): c_int; }
        function main(): i32 { return callee(); }
    "#
            .into(),
        )
        .unwrap();
    let errors = doom_bootstrap::semantic::check(source).unwrap_err();
    assert!(
        errors[0]
            .message
            .contains("requires an unsafe function body")
    );
    let result = doom("run", &fixture("c_round_trip.dm"));
    assert_eq!(result.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&result.stderr).contains("requires native compilation"));
}

#[test]
fn modules_have_scoped_exports_across_source_and_bytecode() {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/modules/main.dm");
    let directory = std::env::temp_dir().join(format!("doom-modules-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let artifact = directory.join("modules.dvm");
    assert!(doom("check", &source).status.success());
    assert_eq!(doom("run", &source).status.code(), Some(42));
    let emitted = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "bytecode"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    assert_eq!(doom("run", &artifact).status.code(), Some(42));
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn modules_report_loading_visibility_cycles_and_dependency_errors() {
    let directory = std::env::temp_dir().join(format!("doom-module-errors-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let main = directory.join("main.dm");
    let helper = directory.join("helper.dm");

    for (root, dependency, expected) in [
        (
            r#"import { f } from "./missing.dm";"#,
            "",
            "main.dm:1:19: error: cannot import",
        ),
        (
            r#"import { f } from "./helper.dm";"#,
            "function f(): i32 { return 1; }",
            "module does not export 'f'",
        ),
        (
            r#"import { f } from "./helper.dm"; function f(): void {}"#,
            "export function f(): void {}",
            "duplicate module binding 'f'",
        ),
        (
            r#"import { f } from "./helper.dm";"#,
            r#"import { f } from "./main.dm";"#,
            "cyclic module import",
        ),
        (
            r#"import { f } from "./helper.dm";"#,
            "export function f(): i32 { return true; }",
            "helper.dm:1:35: error: expected i32, found bool",
        ),
        (
            r#"import { f } from "std/net";"#,
            "",
            "expected a relative module path",
        ),
    ] {
        std::fs::write(&main, root).unwrap();
        std::fs::write(&helper, dependency).unwrap();
        let result = doom("check", &main);
        assert_eq!(result.status.code(), Some(1));
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(expected),
            "{result:?}"
        );
    }

    std::fs::write(
        &main,
        r#"import { f } from "./helper.dm"; function main(): i32 { return f(); }"#,
    )
    .unwrap();
    std::fs::write(&helper, "export function f(): i32 { return 1 / 0; }").unwrap();
    let result = doom("run", &main);
    assert_eq!(result.status.code(), Some(1));
    assert!(
        String::from_utf8_lossy(&result.stderr).contains("helper.dm:1:35: error: division by zero")
    );

    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn cli_help_and_version_use_the_invoked_tool_name() {
    for (tool, executable) in [
        ("doom", env!("CARGO_BIN_EXE_doom")),
        ("doomc", env!("CARGO_BIN_EXE_doomc")),
        ("doom-bootstrap", env!("CARGO_BIN_EXE_doom-bootstrap")),
    ] {
        let command = |args: &[&str]| Command::new(executable).args(args).output().unwrap();
        let help = command(&["build", "--help"]);
        assert!(help.status.success());
        assert!(String::from_utf8_lossy(&help.stdout).contains(&format!("Usage: {tool} build")));
        let version = command(&["--version"]);
        assert!(version.status.success());
        assert!(String::from_utf8_lossy(&version.stdout).starts_with(tool));
        assert!(!command(&["help", "missing"]).status.success());
    }
}

#[test]
fn scalar_structs_copy_and_enforce_field_types() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/structs.dm");
    assert_eq!(doom("run", &path).status.code(), Some(42));
    {
        use doom_bootstrap::{bytecode, ir, semantic, source::Sources, vm};
        let mut sources = Sources::default();
        let checked = semantic::check(sources.load(&path).unwrap()).unwrap();
        let bytes = bytecode::encode(&ir::lower(&checked)).unwrap();
        assert_eq!(vm::run(&bytecode::decode(&bytes).unwrap()).unwrap(), 42);
    }
    for (text, message) in [
        (
            "struct Pair { x: i32; } function main(): i32 { return Pair {}.x; }",
            "missing initializer",
        ),
        (
            "struct Pair { x: i32; } function main(): i32 { return Pair { x: true }.x; }",
            "expected i32",
        ),
        (
            "struct Pair { x: i32; } function main(): i32 { const p = Pair { x: 1 }; p.x = 2; return p.x; }",
            "immutable binding",
        ),
        (
            "struct Pair { x: i32; } function main(): i32 { return Pair { x: 1, x: 2 }.x; }",
            "duplicate field",
        ),
    ] {
        let mut sources = doom_bootstrap::source::Sources::default();
        let source = sources.add(Path::new("structs.dm"), text.into()).unwrap();
        let diagnostics = doom_bootstrap::semantic::check(source).unwrap_err();
        assert!(diagnostics[0].message.contains(message), "{diagnostics:?}");
    }
}

#[test]
fn readonly_slices_work_and_keep_their_lexical_owner() {
    use doom_bootstrap::{ir, semantic, source::Sources, vm};
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/slices.dm");
    assert_eq!(doom("run", &path).status.code(), Some(42));
    for (text, expected) in [
        (
            "function main(): i32 { { const data = [42]; } const view: []i32 = data; return view[0]; }",
            "unknown local",
        ),
        (
            "function main(): i32 { const data = [42]; let view: []i32 = data; return view[0]; }",
            "must be const",
        ),
        (
            "function id(x: i32): i32 { return x; } function main(): i32 { const data = [42]; const view: []i32 = data; return id(view); }",
            "can only be borrowed",
        ),
    ] {
        let mut sources = Sources::default();
        let source = sources.add(Path::new("slice.dm"), text.into()).unwrap();
        let error = semantic::check(source).unwrap_err();
        assert!(error[0].message.contains(expected), "{error:?}");
    }
    let mut sources = Sources::default();
    let source = sources.add(Path::new("bounds.dm"),
        "function main(): i32 { const data = [42]; const view: []i32 = data; return view[-1]; }".into()).unwrap();
    let program = ir::lower(&semantic::check(source).unwrap());
    let bytes = doom_bootstrap::bytecode::encode(&program).unwrap();
    let decoded = doom_bootstrap::bytecode::decode(&bytes).unwrap();
    assert!(
        matches!(vm::run(&decoded), Err(vm::RunError::Trap(error)) if error.message == "index out of bounds")
    );
}

#[test]
fn std_fs_moves_file_handles_and_closes_at_scope_exit() {
    let dir = std::env::temp_dir().join(format!("doom-fs-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("main.dm");
    let artifact = dir.join("main.dvm");
    std::fs::write(dir.join("input"), [42]).unwrap();
    std::fs::write(
        &source,
        r#"
        import { openRead, openWrite, readByte, writeByte } from "std/fs";
        function main(): i32 {
            {
                const input = openRead("input");
                const moved = input;
                const output = openWrite("output");
                writeByte(output, readByte(moved));
            }
            const result = openRead("output");
            const byte = readByte(result);
            if (readByte(result) != -1) { return 1; }
            return byte;
        }
    "#,
    )
    .unwrap();
    let cli = env!("CARGO_BIN_EXE_doom");
    let emit = Command::new(cli)
        .current_dir(&dir)
        .args(["emit", "--kind", "bytecode", "main.dm", "-o", "main.dvm"])
        .output()
        .unwrap();
    assert!(emit.status.success(), "{emit:?}");
    let vm = Command::new(cli)
        .current_dir(&dir)
        .arg("run")
        .arg(&artifact)
        .output()
        .unwrap();
    assert_eq!(vm.status.code(), Some(42), "{vm:?}");
    assert_eq!(std::fs::read(dir.join("output")).unwrap(), [42]);
    let second = Command::new(cli)
        .current_dir(&dir)
        .arg("run")
        .arg(&artifact)
        .output()
        .unwrap();
    assert_eq!(second.status.code(), Some(1), "{second:?}");
    assert!(String::from_utf8_lossy(&second.stderr).contains("cannot open 'output'"));
    std::fs::write(
        &source,
        r#"
        import { openRead, readByte } from "std/fs";
        function main(): i32 {
            const input = openRead("input");
            const moved = input;
            return readByte(input);
        }
    "#,
    )
    .unwrap();
    let bad = Command::new(cli)
        .arg("check")
        .arg(&source)
        .output()
        .unwrap();
    assert_eq!(bad.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&bad.stderr).contains("use of moved file 'input'"));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn bundled_ascii_module_checks_byte_boundaries() {
    let dir = std::env::temp_dir().join(format!("doom-ascii-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("main.dm");
    std::fs::write(
        &source,
        r#"
        import { isDigit, isSpace, isIdentifierStart, isIdentifierContinue } from "std/ascii";
        function main(): i32 {
            if (isDigit(48) && !isDigit(58) && isSpace(10) &&
                !isSpace(160) && isIdentifierStart(95) &&
                isIdentifierContinue(57) && !isIdentifierContinue(-1)) {
                return 42;
            }
            return 0;
        }
    "#,
    )
    .unwrap();
    assert_eq!(doom("run", &source).status.code(), Some(42));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn compiler_can_inspect_tokens_without_checking_a_program() {
    let source = fixture("invalid_syntax.dm");
    let output = Command::new(env!("CARGO_BIN_EXE_doomc"))
        .args(["emit", "--kind", "tokens"])
        .arg(source)
        .output()
        .unwrap();
    assert!(output.status.success(), "{output:?}");
    let listing = String::from_utf8(output.stdout).unwrap();
    assert!(listing.starts_with("0..8\tFunction\t\"function\"\n"));
    assert!(listing.contains("\tInt\t\"42\""));
    assert!(listing.ends_with("\tEof\t\"\"\n"));
}

#[test]
fn growable_buffers_move_and_check_indices() {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/buffers.dm");
    assert_eq!(doom("run", &source).status.code(), Some(42));
    let dir = std::env::temp_dir().join(format!("doom-buffer-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let invalid = dir.join("main.dm");
    for (body, command, expected) in [
        (
            "const moved = data; return byteAt(data, 0);",
            "check",
            "use of moved buffer",
        ),
        (
            "return byteAt(data, -1);",
            "run",
            "buffer index out of bounds",
        ),
        (
            "pushByte(data, 256); return 0;",
            "run",
            "buffer byte must be between 0 and 255",
        ),
    ] {
        std::fs::write(
            &invalid,
            format!(
                r#"
            import {{ newBuffer, byteAt, pushByte }} from "std/bytes";
            function main(): i32 {{ const data = newBuffer(); {body} }}
        "#
            ),
        )
        .unwrap();
        let result = doom(command, &invalid);
        assert_eq!(result.status.code(), Some(1));
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(expected),
            "{result:?}"
        );
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn runtime_paths_are_forwarded_to_source_and_bytecode() {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/runtime_paths.dm");
    let dir = std::env::temp_dir().join(format!("doom-runtime-paths-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let artifact = dir.join("program.dvm");
    let input = dir.join("input data");
    let expected = [0, 42, 255];
    std::fs::write(&input, expected).unwrap();
    let cli = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(cli)
        .args(["emit", "--kind", "bytecode"])
        .arg(&source)
        .arg("-o")
        .arg(&artifact)
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    for (program, name) in [(&source, "first"), (&artifact, "second")] {
        let run = Command::new(cli)
            .current_dir(&dir)
            .arg("run")
            .arg(program)
            .arg("--")
            .arg(&input)
            .arg(name)
            .output()
            .unwrap();
        assert!(run.status.success(), "{run:?}");
        assert_eq!(
            std::fs::read(dir.join(format!("{name}.o"))).unwrap(),
            expected
        );
    }
    let missing = doom("run", &artifact);
    assert_eq!(missing.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&missing.stderr).contains("argument index out of bounds"));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn readonly_buffer_arguments_can_be_reborrowed_but_cannot_escape() {
    let dir = std::env::temp_dir().join(format!("doom-buffer-borrow-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("main.dm");
    let text = |body: &str| {
        format!(
            r#"
        import {{ newBuffer, pushByte, byteAt }} from "std/bytes";
        function first(view: &ByteBuffer): i32 {{ return byteAt(view, 0); }}
        function second(view: &ByteBuffer): i32 {{ {body} }}
        function main(): i32 {{
            const buffer = newBuffer();
            pushByte(buffer, 42);
            const result = second(&buffer);
            pushByte(buffer, 1);
            return result;
        }}
    "#
        )
    };
    std::fs::write(&source, text("return first(&view);")).unwrap();
    assert_eq!(doom("run", &source).status.code(), Some(42));
    for (body, expected) in [
        ("pushByte(view, 0); return 0;", "cannot mutate"),
        ("return first(view);", "require &"),
        (
            "const other = &view; return 0;",
            "only allowed as call arguments",
        ),
    ] {
        std::fs::write(&source, text(body)).unwrap();
        let result = doom("check", &source);
        assert!(
            String::from_utf8_lossy(&result.stderr).contains(expected),
            "{result:?}"
        );
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn exclusive_buffer_borrows_reborrow_and_reject_aliases() {
    let dir = std::env::temp_dir().join(format!("doom-exclusive-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("main.dm");
    let text = |body: &str| {
        format!(
            r#"
        import {{ newBuffer, pushByte, byteAt }} from "std/bytes";
        function add(view: &mut ByteBuffer): void {{ pushByte(view, 42); }}
        function outer(view: &mut ByteBuffer): void {{ add(&mut view); }}
        function both(view: &mut ByteBuffer, other: &ByteBuffer): void {{ return; }}
        function main(): i32 {{
            const buffer = newBuffer();
            {body}
            return byteAt(buffer, 0);
        }}
    "#
        )
    };
    std::fs::write(&source, text("outer(&mut buffer);")).unwrap();
    let result = doom("run", &source);
    assert_eq!(result.status.code(), Some(42), "{result:?}");
    std::fs::write(&source, text("both(&mut buffer, &buffer);")).unwrap();
    let result = doom("check", &source);
    assert_eq!(result.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&result.stderr).contains("aliases another argument"));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn byte_buffers_write_signed_words_in_little_endian() {
    let dir = std::env::temp_dir().join(format!("doom-buffer-word-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("main.dm");
    std::fs::write(
        &source,
        r#"
        import { newBuffer, pushI32LE, byteOrEof } from "std/bytes";
        function main(): i32 {
            const bytes = newBuffer();
            pushI32LE(bytes, -2147483606);
            if (byteOrEof(bytes, 1) != 0 || byteOrEof(bytes, 3) != 128 ||
                byteOrEof(bytes, 4) != -1) { return 1; }
            return byteOrEof(bytes, 0);
        }
    "#,
    )
    .unwrap();
    let result = doom("run", &source);
    assert_eq!(result.status.code(), Some(42), "{result:?}");
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn vm_fuel_override_is_explicit_and_bounded() {
    let cli = env!("CARGO_BIN_EXE_doom");
    let source = fixture("arithmetic.dm");
    let run = |fuel: &str| {
        Command::new(cli)
            .arg("run")
            .arg(&source)
            .args(["--fuel", fuel])
            .output()
            .unwrap()
    };
    let bounded = run("1");
    assert_eq!(bounded.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&bounded.stderr).contains("VM instruction budget exceeded"));
    assert_eq!(run("1000").status.code(), Some(42));
    assert_eq!(run("0").status.code(), Some(1));
}

#[test]
fn simd_round_trips_through_portable_bytecode() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("examples/simd.dm");
    let output = std::env::temp_dir().join(format!("doom-simd-{}.dvm", std::process::id()));
    let compiled = Command::new(env!("CARGO_BIN_EXE_doom"))
        .args(["emit", "--kind", "bytecode"])
        .arg(&source)
        .arg("-o")
        .arg(&output)
        .output()
        .unwrap();
    assert!(compiled.status.success(), "{compiled:?}");
    let result = doom("run", &output);
    std::fs::remove_file(output).unwrap();
    assert_eq!(result.status.code(), Some(42), "{result:?}");
}

#[test]
fn concurrent_emit_publishes_one_complete_artifact() {
    let directory = tempfile::tempdir().unwrap();
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/fibonacci.dm");
    let artifact = directory.path().join("fibonacci.dvm");
    let emit = || {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .args(["emit", "--kind", "bytecode"])
            .arg(&source)
            .arg("-o")
            .arg(&artifact)
            .stderr(std::process::Stdio::piped())
            .spawn()
            .unwrap()
    };
    let first = emit();
    let second = emit();
    let results = [
        first.wait_with_output().unwrap(),
        second.wait_with_output().unwrap(),
    ];
    assert_eq!(
        results
            .iter()
            .filter(|output| output.status.success())
            .count(),
        1
    );
    let run = doom("run", &artifact);
    assert_eq!(run.status.code(), Some(55), "{run:?}");
    assert_eq!(std::fs::read_dir(directory.path()).unwrap().count(), 1);
}

#[test]
fn deps_lists_transitive_edges_and_reports_removed_dependencies() {
    let dir = tempfile::tempdir().unwrap();
    let main = dir.path().join("main.dm");
    let helper = dir.path().join("helper.dm");
    std::fs::write(&main, r#"import { f } from "./helper";"#).unwrap();
    std::fs::write(&helper, r#"import { isDigit } from "std/ascii";"#).unwrap();

    let result = doom("deps", &main);
    assert!(result.status.success(), "{result:?}");
    let listing = String::from_utf8(result.stdout).unwrap();
    assert_eq!(listing.lines().count(), 2);
    assert!(listing.contains("\"std/ascii\"\tbundled"));
    assert!(listing.contains("\"./helper\"\t"));
    assert_eq!(doom("deps", &main).stdout, listing.as_bytes());

    std::fs::remove_file(helper).unwrap();
    let result = doom("deps", &main);
    assert!(!result.status.success(), "{result:?}");
    assert!(result.stdout.is_empty());
    assert!(String::from_utf8_lossy(&result.stderr).contains("cannot import"));
}

#[test]
fn formatter_preserves_comments_and_is_idempotent() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("style.dm");
    let source = "function main(): i32 {\r\n/* {\r\n   original comment }\r\n*/\r\n\tif (true) {\r\nreturn 42; // }\r\n}\r\n return 0;\r\n   }";
    let expected = "function main(): i32 {\r\n/* {\r\n   original comment }\r\n*/\r\n    if (true) {\r\n        return 42; // }\r\n    }\r\n    return 0;\r\n}\r\n";
    std::fs::write(&path, source).unwrap();
    let format = |flags: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("fmt")
            .arg(&path)
            .args(flags)
            .output()
            .unwrap()
    };
    assert!(!format(&["--check"]).status.success());
    assert_eq!(format(&[]).stdout, expected.as_bytes());
    assert_eq!(std::fs::read_to_string(&path).unwrap(), source);
    assert!(format(&["--write"]).status.success());
    assert!(format(&["--check"]).status.success());
    assert_eq!(std::fs::read_to_string(&path).unwrap(), expected);
    std::fs::write(&path, "function broken(").unwrap();
    assert!(!format(&["--write"]).status.success());
    assert_eq!(std::fs::read_to_string(path).unwrap(), "function broken(");
}

#[test]
fn cli_example_handles_commands_utf8_and_bad_arguments() {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/cli.dm");
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("run")
            .arg(&source)
            .arg("--")
            .args(args)
            .output()
            .unwrap()
    };
    for args in [&[][..], &["--help"], &["echo"], &["unknown", "text"]] {
        let result = run(args);
        assert_eq!(
            result.status.code(),
            Some(if args.is_empty() || args == ["--help"] {
                0
            } else {
                2
            })
        );
        assert!(String::from_utf8_lossy(&result.stdout).contains("Usage: doom-cli"));
    }
    for (args, expected) in [
        (["echo", "Doom café"], "Doom café\n"),
        (["echo", ""], "\n"),
        (["upper", "Doom café"], "DOOM CAFé\n"),
    ] {
        let result = run(&args);
        assert!(result.status.success(), "{result:?}");
        assert_eq!(result.stdout, expected.as_bytes());
    }
}
