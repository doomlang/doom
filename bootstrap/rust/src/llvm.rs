//! Lower verified register IR to C11 for Clang's LLVM pipeline.

use std::{
    collections::BTreeSet,
    fmt::Write,
    path::{Path, PathBuf},
    process::Command,
};

use crate::{
    ir::{Function, Op, Program, Value},
    lexer::Kind::{self, *},
    native::{needs_runtime, validate_host},
    semantic::Type,
    syntax::Abi,
    verify::verify,
};

pub(crate) fn build(
    program: &Program,
    output: &Path,
    object: bool,
    optimized: bool,
    lto: bool,
    libraries: &[PathBuf],
) -> Result<(), String> {
    let source = lower(program, !object)?;
    let parent = output
        .parent()
        .filter(|path| !path.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let parent = parent.canonicalize().map_err(|error| error.to_string())?;
    let temp = tempfile::tempdir_in(parent).map_err(|error| error.to_string())?;
    let input = temp.path().join("doom.c");
    let result = temp.path().join("doom-output");
    std::fs::write(&input, source).map_err(|error| error.to_string())?;
    let clang = std::env::var_os("DOOM_CLANG").unwrap_or_else(|| "clang".into());
    let mut command = Command::new(&clang);
    command.args(["-std=c11", if optimized { "-O3" } else { "-O0" }]);
    if object {
        command.args(["-c", "-fPIC"]);
    }
    if lto {
        command.arg("-flto=thin");
    }
    command.arg(input);
    if needs_runtime(program) {
        let runtime = temp.path().join("bytes.c");
        std::fs::write(&runtime, include_str!("../../../runtime/bytes.c"))
            .map_err(|error| error.to_string())?;
        command.arg(runtime);
    }
    for library in libraries {
        command.arg(
            library
                .canonicalize()
                .map_err(|error| format!("{}: {error}", library.display()))?,
        );
    }
    crate::native::configure_checksum(program, &mut command);
    let compiled = command
        .arg("-o")
        .arg(&result)
        .output()
        .map_err(|error| format!("could not invoke {clang:?}: {error}"))?;
    if !compiled.status.success() {
        return Err(format!(
            "Clang/LLVM build failed ({})\n{}",
            compiled.status,
            String::from_utf8_lossy(&compiled.stderr).trim_end()
        ));
    }
    std::fs::hard_link(result, output).map_err(|error| error.to_string())
}

pub(crate) fn optimized_ir(program: &Program) -> Result<String, String> {
    use std::io::{Seek, Write as _};

    let source = lower(program, program.entry.is_some())?;
    let mut input = tempfile::tempfile().map_err(|error| error.to_string())?;
    input
        .write_all(source.as_bytes())
        .map_err(|error| error.to_string())?;
    input.rewind().map_err(|error| error.to_string())?;
    let clang = std::env::var_os("DOOM_CLANG").unwrap_or_else(|| "clang".into());
    let compiled = Command::new(&clang)
        .args([
            "-std=c11",
            "-O3",
            "-x",
            "c",
            "-S",
            "-emit-llvm",
            "-o",
            "-",
            "-",
        ])
        .stdin(input)
        .output()
        .map_err(|error| format!("could not invoke {clang:?}: {error}"))?;
    if !compiled.status.success() {
        return Err(format!(
            "Clang/LLVM IR emission failed ({})\n{}",
            compiled.status,
            String::from_utf8_lossy(&compiled.stderr).trim_end()
        ));
    }
    String::from_utf8(compiled.stdout).map_err(|error| error.to_string())
}

const PREAMBLE: &str = r#"
#ifndef __clang__
#error DOOM's LLVM backend requires Clang
#endif
#include <stdint.h>
#include <stdio.h>
#include <stddef.h>

typedef uint32_t doom_u32x4 __attribute__((vector_size(16)));

struct doom_buffer;
extern void doom_m5_set_args(int32_t, char **);
extern struct doom_buffer *doom_m5_arg(int32_t);
extern int32_t doom_m5_arg_count(void);
extern int32_t doom_m5_println(const char *);
extern int32_t doom_m5_append_literal(struct doom_buffer *, const char *);
extern int32_t doom_m5_print_bytes(const struct doom_buffer *);
extern int32_t doom_m5_sha256_parts(const struct doom_buffer *, struct doom_buffer *);
extern int32_t doom_m5_sha256(const struct doom_buffer *, struct doom_buffer *);
extern int64_t doom_m5_stream_open(const struct doom_buffer *, int32_t);
extern int32_t doom_m5_stream_status(int64_t);
extern int32_t doom_m5_stream_read(int64_t, int32_t, struct doom_buffer *);
extern int32_t doom_m5_stream_write(int64_t, const struct doom_buffer *, int32_t, int32_t);
extern void doom_m5_stream_drop(int64_t);
extern int32_t doom_m5_try_create_dir(const struct doom_buffer *);
extern int32_t doom_m5_try_list_dir(const struct doom_buffer *, struct doom_buffer *);
extern int32_t doom_m5_try_canonical_path(const struct doom_buffer *, struct doom_buffer *);
extern int32_t doom_m5_try_read_file(const struct doom_buffer *, int32_t, struct doom_buffer *);
extern int32_t doom_m5_try_replace_file(const struct doom_buffer *, const struct doom_buffer *);
extern int32_t doom_m5_try_write_file(const struct doom_buffer *, const struct doom_buffer *);
extern struct doom_buffer *doom_m5_new(void);
extern void doom_m5_drop(struct doom_buffer *);
extern int32_t doom_m5_push(struct doom_buffer *, int32_t);
extern int32_t doom_m5_word(struct doom_buffer *, int32_t);
extern int32_t doom_m5_set_word(struct doom_buffer *, int32_t, int32_t);
extern int32_t doom_m5_truncate(struct doom_buffer *, int32_t);
extern int32_t doom_m5_at(const struct doom_buffer *, int32_t);
extern int32_t doom_m5_len(const struct doom_buffer *);
extern const char *doom_m5_path(const struct doom_buffer *);
extern struct doom_buffer *doom_m5_canonical(const struct doom_buffer *);

#define DOOM_CHECK(ok) do { if (!(ok)) __builtin_trap(); } while (0)
"#;

fn lower(program: &Program, executable: bool) -> Result<String, String> {
    verify(program)?;
    validate_host(program, executable)?;
    let mut out = String::from(PREAMBLE);
    let entry = executable.then(|| program.entry.unwrap() as usize);
    let prefix = if cfg!(target_os = "macos") { "_" } else { "" };

    for (index, function) in program.functions.iter().enumerate() {
        if function.results.len() > 1 {
            writeln!(out, "struct doom_result_{index} {{").unwrap();
            for (field, &ty) in function.results.iter().enumerate() {
                writeln!(out, "  {} v{field};", c_type(ty)).unwrap();
            }
            writeln!(out, "}};").unwrap();
        }
        let external = function.abi != Abi::Doom && entry != Some(index);
        signature(&mut out, function, index, external);
        if external {
            writeln!(out, " __asm__(\"{prefix}{}\");", function.name).unwrap();
        } else {
            writeln!(out, ";").unwrap();
        }
    }

    for (index, function) in program.functions.iter().enumerate() {
        if function.abi == Abi::CImport {
            continue;
        }
        signature(
            &mut out,
            function,
            index,
            function.abi == Abi::CExport && entry != Some(index),
        );
        writeln!(out, " {{").unwrap();
        for (reg, &ty) in function.registers.iter().enumerate().skip(function.params) {
            writeln!(out, "  {} r{reg};", c_type(ty)).unwrap();
        }
        let targets: BTreeSet<_> = function
            .code
            .iter()
            .filter_map(|instruction| match instruction.op {
                Op::Branch { target, .. } | Op::Jump(target) => Some(target as usize),
                _ => None,
            })
            .collect();
        for (pc, instruction) in function.code.iter().enumerate() {
            if targets.contains(&pc) {
                writeln!(out, "label_{pc}: ;").unwrap();
            }
            lower_instruction(&mut out, program, function, index, pc, &instruction.op);
        }
        writeln!(out, "}}").unwrap();
    }
    if let Some(entry) = entry {
        writeln!(out, "int main(int argc, char **argv) {{").unwrap();
        if needs_runtime(program) {
            writeln!(out, "  doom_m5_set_args(argc, argv);").unwrap();
        }
        writeln!(out, "  return doom_fn_{entry}();\n}}").unwrap();
    }
    Ok(out)
}

fn c_type(ty: Type) -> &'static str {
    match ty {
        Type::I32 => "int32_t",
        Type::I64 | Type::FileStream => "int64_t",
        Type::Bool => "uint8_t",
        Type::File => "FILE *",
        Type::Buffer | Type::BufferMut => "struct doom_buffer *",
        Type::BufferRef => "const struct doom_buffer *",
        _ => unreachable!("verified register type"),
    }
}

fn signature(out: &mut String, function: &Function, index: usize, external: bool) {
    if !external {
        write!(out, "static ").unwrap();
    }
    match function.results.as_slice() {
        [] => write!(out, "void").unwrap(),
        [ty] => write!(out, "{}", c_type(*ty)).unwrap(),
        _ => write!(out, "struct doom_result_{index}").unwrap(),
    }
    write!(out, " doom_fn_{index}(").unwrap();
    if function.params == 0 {
        write!(out, "void").unwrap();
    }
    for (reg, &ty) in function.registers[..function.params].iter().enumerate() {
        if reg > 0 {
            write!(out, ", ").unwrap();
        }
        write!(out, "{} r{reg}", c_type(ty)).unwrap();
    }
    write!(out, ")").unwrap();
}

fn literal(value: Value) -> String {
    match value {
        Value::Bool(value) => u8::from(value).to_string(),
        Value::I32(i32::MIN) => "INT32_MIN".into(),
        Value::I64(i64::MIN) => "INT64_MIN".into(),
        Value::I32(value) => format!("INT32_C({value})"),
        Value::I64(value) => format!("INT64_C({value})"),
    }
}

fn c_string(text: &str) -> String {
    let mut result = String::from("\"");
    for byte in text.bytes() {
        write!(result, "\\x{byte:02x}").unwrap();
    }
    result.push('"');
    result
}

fn lower_instruction(
    out: &mut String,
    program: &Program,
    function: &Function,
    index: usize,
    pc: usize,
    op: &Op,
) {
    match *op {
        Op::Load(dest, value) => writeln!(out, "  r{dest} = {};", literal(value)).unwrap(),
        Op::Copy(dest, src) | Op::MoveOwner(dest, src) => {
            writeln!(out, "  r{dest} = r{src};").unwrap()
        }
        Op::Unary(dest, Bang, src) => writeln!(out, "  r{dest} = !r{src};").unwrap(),
        Op::Unary(dest, Minus, src) => writeln!(
            out,
            "  DOOM_CHECK(!__builtin_sub_overflow(0, r{src}, &r{dest}));"
        )
        .unwrap(),
        Op::Unary(..) => unreachable!("verified unary operator"),
        Op::Binary(dest, op, lhs, rhs) => emit_binary(out, function, dest, op, lhs, rhs),
        Op::Cast(dest, src) => {
            if function.registers[dest as usize] == Type::I32 {
                writeln!(
                    out,
                    "  DOOM_CHECK(r{src} >= INT32_MIN && r{src} <= INT32_MAX);"
                )
                .unwrap();
            }
            writeln!(
                out,
                "  r{dest} = ({})r{src};",
                c_type(function.registers[dest as usize])
            )
            .unwrap();
        }
        Op::SimdBinary(dest, op, lhs, rhs) => {
            use crate::ir::SimdOp;
            let operator = match op {
                SimdOp::Add => "+",
                SimdOp::And => "&",
                SimdOp::Or => "|",
                SimdOp::Xor => "^",
            };
            let pack = |base| {
                format!(
                    "(doom_u32x4){{(uint32_t)r{base}, (uint32_t)r{}, (uint32_t)r{}, (uint32_t)r{}}}",
                    base + 1,
                    base + 2,
                    base + 3
                )
            };
            writeln!(
                out,
                "  doom_u32x4 vector_{pc} = {} {operator} {};",
                pack(lhs),
                pack(rhs)
            )
            .unwrap();
            writeln!(out, "  int32_t lanes_{pc}[4];").unwrap();
            writeln!(
                out,
                "  __builtin_memcpy(lanes_{pc}, &vector_{pc}, sizeof lanes_{pc});"
            )
            .unwrap();
            for lane in 0..4 {
                writeln!(out, "  r{} = lanes_{pc}[{lane}];", dest + lane).unwrap();
            }
        }
        Op::Index {
            dest,
            base,
            length,
            index,
        } => {
            writeln!(out, "  DOOM_CHECK((uint32_t)r{index} < {length});").unwrap();
            write!(out, "  r{dest} = ((int32_t[]){{").unwrap();
            for reg in base..base + length {
                write!(out, "r{reg},").unwrap();
            }
            writeln!(out, "}})[r{index}];").unwrap();
        }
        Op::OpenFile {
            dest,
            ref path,
            write,
        } => emit_open(out, dest, &c_string(path), write),
        Op::RuntimePath {
            dest,
            buffer,
            write,
        } => {
            writeln!(out, "  const char *path_{pc} = doom_m5_path(r{buffer});\n  DOOM_CHECK(path_{pc} != NULL);").unwrap();
            emit_open(out, dest, &format!("path_{pc}"), write);
        }
        Op::OpenStream { dest, path, write } => writeln!(
            out,
            "  r{dest} = doom_m5_stream_open(r{path}, {});",
            i32::from(write)
        )
        .unwrap(),
        Op::StreamStatus(dest, stream) => {
            writeln!(out, "  r{dest} = doom_m5_stream_status(r{stream});").unwrap()
        }
        Op::ReadChunk {
            dest,
            stream,
            limit,
            output,
        } => writeln!(
            out,
            "  r{dest} = doom_m5_stream_read(r{stream}, r{limit}, r{output});"
        )
        .unwrap(),
        Op::WriteChunk {
            dest,
            stream,
            input,
            start,
            end,
        } => writeln!(
            out,
            "  r{dest} = doom_m5_stream_write(r{stream}, r{input}, r{start}, r{end});"
        )
        .unwrap(),
        Op::ReadFile(dest, file) => writeln!(
            out,
            "  r{dest} = fgetc(r{file});\n  DOOM_CHECK(!ferror(r{file}));"
        )
        .unwrap(),
        Op::WriteFile(file, src) => writeln!(
            out,
            "  DOOM_CHECK((uint32_t)r{src} <= 255);\n  DOOM_CHECK(fputc(r{src}, r{file}) >= 0);"
        )
        .unwrap(),
        Op::Sha256Parts {
            dest,
            input,
            output,
        } => writeln!(
            out,
            "  r{dest} = doom_m5_sha256_parts(r{input}, r{output});"
        )
        .unwrap(),
        Op::Sha256Bytes {
            dest,
            input,
            output,
        } => writeln!(out, "  r{dest} = doom_m5_sha256(r{input}, r{output});").unwrap(),
        Op::TryCreateDirectory(dest, path) => {
            writeln!(out, "  r{dest} = doom_m5_try_create_dir(r{path});").unwrap()
        }
        Op::TryListDir { dest, path, output } => {
            writeln!(out, "  r{dest} = doom_m5_try_list_dir(r{path}, r{output});").unwrap()
        }
        Op::TryCanonicalPath { dest, path, output } => writeln!(
            out,
            "  r{dest} = doom_m5_try_canonical_path(r{path}, r{output});"
        )
        .unwrap(),
        Op::TryReadFile {
            dest,
            path,
            limit,
            output,
        } => writeln!(
            out,
            "  r{dest} = doom_m5_try_read_file(r{path}, r{limit}, r{output});"
        )
        .unwrap(),
        Op::TryWriteFile { dest, path, input } => writeln!(
            out,
            "  r{dest} = doom_m5_try_write_file(r{path}, r{input});"
        )
        .unwrap(),
        Op::TryReplaceFile { dest, path, input } => writeln!(
            out,
            "  r{dest} = doom_m5_try_replace_file(r{path}, r{input});"
        )
        .unwrap(),
        Op::DropOwner(reg) => match function.registers[reg as usize] {
            Type::File => writeln!(out, "  DOOM_CHECK(!fclose(r{reg}));").unwrap(),
            Type::FileStream => writeln!(out, "  doom_m5_stream_drop(r{reg});").unwrap(),
            _ => writeln!(out, "  doom_m5_drop(r{reg});").unwrap(),
        },
        Op::NewBuffer(dest) => emit_buffer(out, dest, "doom_m5_new()"),
        Op::ArgumentCount(dest) => writeln!(out, "  r{dest} = doom_m5_arg_count();").unwrap(),
        Op::AppendLiteral {
            dest,
            output,
            ref text,
        } => writeln!(
            out,
            "  r{dest} = doom_m5_append_literal(r{output}, {});",
            c_string(text)
        )
        .unwrap(),
        Op::PrintBytes(buffer) => {
            writeln!(out, "  DOOM_CHECK(doom_m5_print_bytes(r{buffer}) == 0);").unwrap()
        }
        Op::PrintLine(ref text) => writeln!(
            out,
            "  DOOM_CHECK(doom_m5_println({}) == 0);",
            c_string(text)
        )
        .unwrap(),
        Op::Argument(dest, src) => emit_buffer(out, dest, &format!("doom_m5_arg(r{src})")),
        Op::CanonicalPath(dest, src) => {
            emit_buffer(out, dest, &format!("doom_m5_canonical(r{src})"))
        }
        Op::PushByte(buffer, src) => {
            writeln!(out, "  DOOM_CHECK(!doom_m5_push(r{buffer}, r{src}));").unwrap()
        }
        Op::PushWord(buffer, src) => {
            writeln!(out, "  DOOM_CHECK(!doom_m5_word(r{buffer}, r{src}));").unwrap()
        }
        Op::SetWord(buffer, offset, src) => writeln!(
            out,
            "  DOOM_CHECK(!doom_m5_set_word(r{buffer}, r{offset}, r{src}));"
        )
        .unwrap(),
        Op::Truncate(buffer, src) => {
            writeln!(out, "  DOOM_CHECK(!doom_m5_truncate(r{buffer}, r{src}));").unwrap()
        }
        Op::BufferByte(dest, buffer, src) | Op::ByteOrEof(dest, buffer, src) => {
            writeln!(out, "  r{dest} = doom_m5_at(r{buffer}, r{src});").unwrap();
            let checked = if matches!(op, Op::ByteOrEof(..)) {
                src
            } else {
                dest
            };
            writeln!(out, "  DOOM_CHECK(r{checked} >= 0);").unwrap();
        }
        Op::BufferLen(dest, src) => writeln!(out, "  r{dest} = doom_m5_len(r{src});").unwrap(),
        Op::Call(dest, target, ref args) => {
            let count = program.functions[target as usize].results.len();
            match dest {
                Some(dest) if count == 1 => write!(out, "  r{dest} = ").unwrap(),
                Some(_) => write!(out, "  struct doom_result_{target} call_{pc} = ").unwrap(),
                None => write!(out, "  ").unwrap(),
            }
            write!(out, "doom_fn_{target}(").unwrap();
            for (arg_index, reg) in args.iter().enumerate() {
                if arg_index > 0 {
                    write!(out, ", ").unwrap();
                }
                write!(out, "r{reg}").unwrap();
            }
            writeln!(out, ");").unwrap();
            if let Some(dest) = dest.filter(|_| count > 1) {
                for field in 0..count {
                    writeln!(out, "  r{} = call_{pc}.v{field};", dest as usize + field).unwrap();
                }
            }
        }
        Op::Branch { test, when, target } => {
            let negate = if when { "" } else { "!" };
            writeln!(out, "  if ({negate}r{test}) goto label_{target};").unwrap();
        }
        Op::Jump(target) => writeln!(out, "  goto label_{target};").unwrap(),
        Op::Return(None) => writeln!(out, "  return;").unwrap(),
        Op::Return(Some(reg)) if function.results.len() == 1 => {
            writeln!(out, "  return r{reg};").unwrap()
        }
        Op::Return(Some(reg)) => {
            write!(out, "  return (struct doom_result_{index}){{").unwrap();
            for offset in 0..function.results.len() {
                write!(out, "r{},", reg as usize + offset).unwrap();
            }
            writeln!(out, "}};").unwrap();
        }
    }
}

fn emit_binary(out: &mut String, function: &Function, dest: u32, op: Kind, lhs: u32, rhs: u32) {
    let operator = match op {
        Plus => "add",
        Minus => "sub",
        Star => "mul",
        _ => "",
    };
    if !operator.is_empty() {
        writeln!(
            out,
            "  DOOM_CHECK(!__builtin_{operator}_overflow(r{lhs}, r{rhs}, &r{dest}));"
        )
        .unwrap();
        return;
    }
    if matches!(op, Slash | Percent) {
        let min = if function.registers[lhs as usize] == Type::I32 {
            "INT32_MIN"
        } else {
            "INT64_MIN"
        };
        writeln!(
            out,
            "  DOOM_CHECK(r{rhs} != 0 && !(r{lhs} == {min} && r{rhs} == -1));"
        )
        .unwrap();
    }
    let operator = match op {
        Slash => "/",
        Percent => "%",
        EqualEqual => "==",
        BangEqual => "!=",
        Less => "<",
        LessEqual => "<=",
        Greater => ">",
        GreaterEqual => ">=",
        _ => unreachable!("verified binary operator"),
    };
    writeln!(out, "  r{dest} = r{lhs} {operator} r{rhs};").unwrap();
}

fn emit_open(out: &mut String, dest: u32, path: &str, write: bool) {
    let mode = if write { "wbx" } else { "rb" };
    writeln!(
        out,
        "  r{dest} = fopen({path}, \"{mode}\");\n  DOOM_CHECK(r{dest} != NULL);"
    )
    .unwrap();
}

fn emit_buffer(out: &mut String, dest: u32, expr: &str) {
    writeln!(out, "  r{dest} = {expr};\n  DOOM_CHECK(r{dest} != NULL);").unwrap();
}
