use std::{path::Path, process::Command};

const FUEL: &str = "800000000";

#[test]
fn successive_doom_compiler_generations_are_reproducible() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("compiler/emit.dm");
    let ascii = root.join("std/ascii.dm");
    let directory = std::env::temp_dir().join(format!("doom-self-host-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let stage1 = directory.join("stage1");
    let stage2 = directory.join("stage2.dvm");
    let stage3 = directory.join("stage3.dvm");
    let doom = env!("CARGO_BIN_EXE_doom");

    let native = cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(target_os = "linux", target_arch = "x86_64"),
        )
    ));
    let bootstrap = if native {
        Command::new(doom)
            .arg("build")
            .arg(&source)
            .arg("--release")
            .arg("-o")
            .arg(&stage1)
            .output()
            .unwrap()
    } else {
        let cache = directory.join("cache");
        let cold = directory.join("cold.dvm");
        let warm = stage1.with_extension("dvm");
        for output in [&cold, &warm] {
            let build = Command::new(doom)
                .args(["emit", "--kind", "bytecode"])
                .arg(&source)
                .arg("-o")
                .arg(output)
                .arg("--cache-dir")
                .arg(&cache)
                .output()
                .unwrap();
            assert!(build.status.success(), "{build:?}");
        }
        let clean = directory.join("clean.dvm");
        let built = Command::new(doom)
            .args(["emit", "--kind", "bytecode"])
            .arg(&source)
            .arg("-o")
            .arg(&clean)
            .output()
            .unwrap();
        assert!(built.status.success(), "{built:?}");
        let bytes = std::fs::read(warm).unwrap();
        assert_eq!(bytes, std::fs::read(cold).unwrap());
        assert_eq!(bytes, std::fs::read(clean).unwrap());
        assert_eq!(
            std::fs::read_dir(cache)
                .unwrap()
                .filter(|entry| entry.as_ref().unwrap().path().is_file())
                .count(),
            1
        );
        built
    };
    assert!(bootstrap.status.success(), "{bootstrap:?}");

    let build = if native {
        Command::new(&stage1)
            .arg(&source)
            .arg(&stage2)
            .arg(&ascii)
            .output()
            .unwrap()
    } else {
        Command::new(doom)
            .arg("run")
            .arg(stage1.with_extension("dvm"))
            .args(["--fuel", FUEL, "--"])
            .arg(&source)
            .arg(&stage2)
            .arg(&ascii)
            .output()
            .unwrap()
    };
    assert!(build.status.success(), "{build:?}");
    let rebuild = Command::new(doom)
        .arg("run")
        .arg(&stage2)
        .args(["--fuel", FUEL, "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&stage3)
        .arg("--std-ascii")
        .arg(&ascii)
        .output()
        .unwrap();
    assert!(rebuild.status.success(), "{rebuild:?}");
    assert_eq!(
        std::fs::read(&stage2).unwrap(),
        std::fs::read(&stage3).unwrap()
    );

    if native {
        let native_compiler = directory.join("stage3-native");
        let stage4 = directory.join("stage4.dvm");
        let result = Command::new(doom)
            .arg("build")
            .arg(&stage3)
            .args(["--release", "-o"])
            .arg(&native_compiler)
            .output()
            .unwrap();
        assert!(result.status.success(), "{result:?}");
        let result = Command::new(&native_compiler)
            .arg("emit")
            .arg(&source)
            .arg("-o")
            .arg(&stage4)
            .arg("--std-dir")
            .arg(root.join("std"))
            .output()
            .unwrap();
        assert!(result.status.success(), "{result:?}");
        assert_eq!(
            std::fs::read(&stage3).unwrap(),
            std::fs::read(stage4).unwrap()
        );

        let compiler_c = directory.join("stage4.c");
        let emitted = Command::new(&native_compiler)
            .args(["emit", "--kind", "c-source"])
            .arg(&source)
            .arg("-o")
            .arg(&compiler_c)
            .arg("--std-dir")
            .arg(root.join("std"))
            .output()
            .unwrap();
        assert!(emitted.status.success(), "{emitted:?}");
        let c_compiler = directory.join("stage4-c11");
        let mut cc = Command::new("cc");
        cc.args([
            "-std=c11",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-DDOOM_SHA256",
            "-I",
        ])
        .arg(root.join("runtime"))
        .arg(&compiler_c)
        .arg(root.join("runtime/bytes.c"));
        if cfg!(target_os = "linux") {
            cc.arg("-lcrypto");
        }
        let linked = cc.arg("-o").arg(&c_compiler).output().unwrap();
        assert!(linked.status.success(), "{linked:?}");
        let reproduced_c = directory.join("stage5.c");
        let emitted = Command::new(c_compiler)
            .args(["emit", "--kind", "c-source"])
            .arg(&source)
            .arg("-o")
            .arg(&reproduced_c)
            .arg("--std-dir")
            .arg(root.join("std"))
            .output()
            .unwrap();
        assert!(emitted.status.success(), "{emitted:?}");
        assert_eq!(
            std::fs::read(compiler_c).unwrap(),
            std::fs::read(reproduced_c).unwrap()
        );
    }

    let mut translations = Vec::new();
    for (index, compiler) in [&stage2, &stage3].into_iter().enumerate() {
        let c = directory.join(format!("fibonacci-{index}.c"));
        let lowered = Command::new(doom)
            .arg("run")
            .arg(compiler)
            .args(["--fuel", FUEL, "--", "emit", "--kind", "c-source"])
            .arg(root.join("examples/fibonacci.dm"))
            .arg("-o")
            .arg(&c)
            .output()
            .unwrap();
        assert!(lowered.status.success(), "{lowered:?}");
        translations.push(std::fs::read_to_string(c).unwrap());
    }
    assert!(translations[0].contains("int main(void)"));
    assert_eq!(translations[0], translations[1]);

    for (index, (file, expected, args, stdout)) in [
        ("examples/fibonacci.dm", 55, &[][..], &b""[..]),
        ("examples/modules/main.dm", 42, &[][..], &b""[..]),
        ("examples/struct_modules/main.dm", 42, &[][..], &b""[..]),
        ("examples/buffers.dm", 42, &[][..], &b""[..]),
        ("examples/simd.dm", 42, &[][..], &b""[..]),
        (
            "bootstrap/rust/tests/fixtures/std_buffer.dm",
            42,
            &[][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_text_num.dm",
            42,
            &[
                "--",
                "-9223372036854775808",
                "9223372036854775808",
                "  Doom café  ",
            ][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_i32vec.dm",
            42,
            &[][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_hex.dm",
            42,
            &["--", "007fFf", ":007fff", "001g", "f"][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/generic_specialization.dm",
            42,
            &[][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_utf8.dm",
            42,
            &["--", "Aé€😀"][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_csv.dm",
            42,
            &[
                "--",
                "\"a,\"\"b\n\",last\r\n,",
                "a,\"b\n",
                "\"a,\"\"b\n\"",
                "last",
                "\"bad\"x",
            ][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_binary.dm",
            42,
            &[][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_semver.dm",
            42,
            &[
                "--",
                "18446744073709551615.0.1-rc.2+001",
                "1.0.0-01",
                "18446744073709551616.0.0",
                "1.2.3+",
                ">= 1.2.3-rc.1, <2, 1.x",
                "1.x.2",
            ][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/std_toml.dm",
            42,
            &[
                "--",
                r#""a\t\u00e9\U0001f600\\""#,
                "a\té😀\\",
                r#""\uD800""#,
                r"'a\n'",
                r"a\n",
                "\"\"\"\r\nline\\ \r\n \t next\"\"\"\"",
                "linenext\"",
            ][..],
            &b""[..],
        ),
        (
            "bootstrap/rust/tests/fixtures/json_document.dm",
            0,
            &["--", r#"["é",true]"#][..],
            b"2 0 11 4\n3 1 5 3\n5 6 10 4\n",
        ),
        (
            "bootstrap/rust/tests/fixtures/base64.dm",
            0,
            &["--", "encode", "foobar"][..],
            b"Zm9vYmFy",
        ),
        ("examples/slices.dm", 42, &[][..], &b""[..]),
        (
            "bootstrap/rust/tests/fixtures/loop_control.dm",
            42,
            &[][..],
            &b""[..],
        ),
        (
            "examples/cli.dm",
            0,
            &["--", "upper", "Doom café"][..],
            "DOOM CAFé\n".as_bytes(),
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let source = root.join(file);
        let reference_run = Command::new(doom)
            .arg("run")
            .arg(&source)
            .args(args)
            .output()
            .unwrap();
        assert_eq!(
            reference_run.status.code(),
            Some(expected),
            "{file}: {reference_run:?}"
        );
        assert_eq!(reference_run.stdout, stdout, "{file}: {reference_run:?}");
        let mut reference = None;
        for (generation, compiler) in [&stage2, &stage3].into_iter().enumerate() {
            let fixture = directory.join(format!("fixture-{generation}-{index}.dvm"));
            let compiled = Command::new(doom)
                .arg("run")
                .arg(compiler)
                .args(["--fuel", FUEL, "--"])
                .arg(&source)
                .arg(&fixture)
                .arg(&ascii)
                .output()
                .unwrap();
            assert!(compiled.status.success(), "{file}: {compiled:?}");
            let emitted = std::fs::read(&fixture).unwrap();
            if let Some(ref previous) = reference {
                assert_eq!(previous, &emitted, "{file}");
            }
            reference = Some(emitted);
            let executed = Command::new(doom)
                .arg("run")
                .arg(&fixture)
                .args(args)
                .output()
                .unwrap();
            assert_eq!(
                executed.status.code(),
                Some(expected),
                "{file}: {executed:?}"
            );
            assert_eq!(executed.stdout, stdout, "{file}: {executed:?}");
        }
    }

    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn cli_intrinsics_work_in_bootstrap_and_doom_emitted_bytecode() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let directory =
        std::env::temp_dir().join(format!("doom-cli-intrinsics-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let source = directory.join("cli.dm");
    let bytecode = directory.join("cli.dvm");
    std::fs::write(
        &source,
        r#"
        import { argCount, newBuffer, pushByte } from "std/bytes";
        import { printBytes, println } from "std/io";
        function write(buffer: &ByteBuffer): void {
            printBytes(buffer);
        }
        function main(): i32 {
            println("hello DOOM");
            const buffer = newBuffer();
            printBytes(buffer);
            pushByte(buffer, 65);
            pushByte(buffer, 0);
            pushByte(buffer, 255);
            write(&buffer);
            println("");
            return argCount();
        }
        "#,
    )
    .unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let built = Command::new(doom)
        .arg("run")
        .arg(root.join("compiler/emit.dm"))
        .arg("--")
        .arg(&source)
        .arg(&bytecode)
        .output()
        .unwrap();
    assert!(built.status.success(), "{built:?}");
    for input in [&source, &bytecode] {
        let run = Command::new(doom)
            .arg("run")
            .arg(input)
            .args(["--", "one", "two"])
            .output()
            .unwrap();
        assert_eq!(run.status.code(), Some(2), "{run:?}");
        assert_eq!(run.stdout, b"hello DOOM\nA\0\xff\n");
    }
    if cfg!(all(
        feature = "native",
        any(
            all(target_os = "macos", target_arch = "aarch64"),
            all(target_os = "linux", target_arch = "x86_64")
        )
    )) {
        for backend in ["cranelift", "llvm"] {
            let executable = directory.join(backend);
            let built = Command::new(doom)
                .arg("build")
                .arg(&source)
                .args(["--backend", backend, "-o"])
                .arg(&executable)
                .output()
                .unwrap();
            assert!(built.status.success(), "{built:?}");
            let run = Command::new(executable)
                .args(["one", "two"])
                .output()
                .unwrap();
            assert_eq!(run.status.code(), Some(2), "{run:?}");
            assert_eq!(run.stdout, b"hello DOOM\nA\0\xff\n");
        }
    }
    std::fs::remove_dir_all(directory).unwrap();
}
