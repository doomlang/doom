use std::{path::Path, process::Command};

use doom_bootstrap::{
    lexer::{Kind, lex},
    source::Sources,
};

#[test]
fn doom_scanner_matches_rust_token_boundaries_on_shared_corpus() {
    let source_file =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/frontend/lexer.dm");
    let root = std::env::temp_dir().join(format!("doom-lexer-port-{}", std::process::id()));
    std::fs::create_dir(&root).unwrap();
    let source_path = root.join("source.dm");
    let output_path = root.join("tokens.bin");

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
        let path = root.join("lexer");
        let built = Command::new(env!("CARGO_BIN_EXE_doom"))
            .arg("build")
            .arg(&source_file)
            .arg("-o")
            .arg(&path)
            .output()
            .unwrap();
        assert!(built.status.success(), "{built:?}");
        Some(path)
    } else {
        None
    };

    let inputs = [
        include_str!("../../../examples/fibonacci.dm"),
        include_str!("fixtures/loop_control.dm"),
        include_str!("../../../examples/slices.dm"),
        include_str!("../../../examples/structs.dm"),
        include_str!("../../../compiler/frontend/lexer.dm"),
        "// unicode in comments: 🧪\n /* a **/ \"x/\" <= >= == != ++ -- => << >> . [ ]",
        "",
    ];

    for text in inputs {
        std::fs::write(&source_path, text).unwrap();
        let mut sources = Sources::default();
        let source = sources.load(&source_path).unwrap();
        let expected = lex(source)
            .unwrap()
            .iter()
            .map(|token| code(token.kind))
            .collect::<Vec<_>>();
        let output = Command::new(env!("CARGO_BIN_EXE_doom"))
            .current_dir(&root)
            .arg("run")
            .arg(&source_file)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}: {output:?}",
            text.lines().next().unwrap_or("")
        );
        assert_eq!(std::fs::read(&output_path).unwrap(), expected);
        std::fs::remove_file(&output_path).unwrap();
        if let Some(native) = &native {
            let output = Command::new(native).current_dir(&root).output().unwrap();
            assert!(output.status.success(), "{output:?}");
            assert_eq!(std::fs::read(&output_path).unwrap(), expected);
            std::fs::remove_file(&output_path).unwrap();
        }
    }

    for text in ["/* never closed", "\"never closed", "123suffix"] {
        std::fs::write(&source_path, text).unwrap();
        let output = Command::new(env!("CARGO_BIN_EXE_doom"))
            .current_dir(&root)
            .arg("run")
            .arg(&source_file)
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(2), "{output:?}");
        std::fs::remove_file(&output_path).unwrap();
    }
    std::fs::remove_dir_all(&root).unwrap();
}

fn code(kind: Kind) -> u8 {
    use Kind::*;
    match kind {
        Eof => 0,
        Ident | Extern | Export | Import | From | Unsafe | Function | Let | Const | Return | If
        | Else | While | Break | Continue | Struct | As | True | False | Reserved => 1,
        Int => 2,
        StringLiteral => 3,
        EqualEqual => 128,
        BangEqual => 129,
        LessEqual => 130,
        GreaterEqual => 131,
        AndAnd => 132,
        OrOr => 133,
        Unsupported => 134,
        OpenParen => b'(',
        CloseParen => b')',
        OpenBrace => b'{',
        CloseBrace => b'}',
        OpenBracket => b'[',
        CloseBracket => b']',
        Colon => b':',
        Semicolon => b';',
        Comma => b',',
        Dot => b'.',
        Amp => b'&',
        Plus => b'+',
        Minus => b'-',
        Star => b'*',
        Slash => b'/',
        Percent => b'%',
        Equal => b'=',
        Bang => b'!',
        Less => b'<',
        Greater => b'>',
    }
}
