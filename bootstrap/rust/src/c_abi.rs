//! C declarations for the scalar export subset.

use std::fmt::Write;

use crate::{
    semantic::{Checked, Type},
    syntax::Abi,
};

pub(crate) fn header(checked: &Checked) -> String {
    let mut output = String::from("#include <stdint.h>\n\n");
    for function in checked.functions.iter().filter(|f| f.abi == Abi::CExport) {
        let params = if function.params.is_empty() {
            "void".into()
        } else {
            function
                .params
                .iter()
                .map(|&ty| c_type(ty))
                .collect::<Vec<_>>()
                .join(", ")
        };
        writeln!(
            output,
            "{} {}({params});",
            c_type(function.result),
            function.name
        )
        .unwrap();
    }
    output
}

fn c_type(ty: Type) -> &'static str {
    match ty {
        Type::I32 => "int32_t",
        Type::I64 => "int64_t",
        Type::Void => "void",
        Type::Bool => unreachable!("checked scalar C signature"),
    }
}

// C keywords and the standard typedefs included by the generated header.
pub(crate) fn reserved_name(name: &str) -> bool {
    const KEYWORDS: &[&str] = &[
        "alignas",
        "alignof",
        "auto",
        "bool",
        "break",
        "case",
        "char",
        "const",
        "constexpr",
        "continue",
        "default",
        "do",
        "double",
        "else",
        "enum",
        "extern",
        "false",
        "float",
        "for",
        "goto",
        "if",
        "inline",
        "int",
        "long",
        "nullptr",
        "register",
        "restrict",
        "return",
        "short",
        "signed",
        "sizeof",
        "static",
        "static_assert",
        "struct",
        "switch",
        "thread_local",
        "true",
        "typedef",
        "typeof",
        "typeof_unqual",
        "union",
        "unsigned",
        "void",
        "volatile",
        "while",
        "_Alignas",
        "_Alignof",
        "_Atomic",
        "_BitInt",
        "_Bool",
        "_Complex",
        "_Decimal128",
        "_Decimal32",
        "_Decimal64",
        "_Generic",
        "_Imaginary",
        "_Noreturn",
        "_Static_assert",
        "_Thread_local",
    ];
    KEYWORDS.contains(&name)
        || ["int", "uint"].iter().any(|prefix| {
            name.strip_prefix(prefix).is_some_and(|suffix| {
                matches!(suffix, "ptr_t" | "max_t")
                    || ["8_t", "16_t", "32_t", "64_t"].iter().any(|width| {
                        suffix == *width
                            || suffix.strip_prefix("_least") == Some(width)
                            || suffix.strip_prefix("_fast") == Some(width)
                    })
            })
        })
}
