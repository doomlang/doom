//! Versioned little-endian wire representation of the register instruction set.

use crate::{
    ir::{Function, Instruction, Op, Program, Value},
    lexer::Kind::{self, *},
    semantic::Type,
    source::{FileId, Span},
    syntax::Abi,
    verify::{verify, verify_portable},
};

const MAGIC: &[u8] = b"DVM\0";
const LINK_MAGIC: &[u8] = b"DLI\0";
const VERSION: u32 = 24;
pub const MAX_BYTES: usize = 32 * 1024 * 1024;
const ABSENT: u32 = u32::MAX;
const OPERATORS: &[Kind] = &[
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Bang,
    EqualEqual,
    BangEqual,
    Less,
    LessEqual,
    Greater,
    GreaterEqual,
];

fn type_tag(ty: Type) -> u8 {
    match ty {
        Type::Void => 0,
        Type::Bool => 1,
        Type::I32 => 2,
        Type::I64 => 3,
        Type::File => 4,
        Type::Buffer => 5,
        Type::BufferRef => 6,
        Type::BufferMut => 7,
        Type::FileStream => 9,
        _ => unreachable!("aggregate lowered to scalar registers"),
    }
}

fn word(bytes: &mut Vec<u8>, value: u32) {
    bytes.extend(value.to_le_bytes());
}

pub fn encode(program: &Program) -> Result<Vec<u8>, String> {
    verify_portable(program)?;
    encode_stream(program, false)
}

pub(crate) fn encode_link_ir(program: &Program) -> Result<Vec<u8>, String> {
    verify(program)?;
    encode_stream(program, true)
}

fn encode_stream(program: &Program, native: bool) -> Result<Vec<u8>, String> {
    let mut bytes = if native { LINK_MAGIC } else { MAGIC }.to_vec();
    word(&mut bytes, VERSION);
    word(&mut bytes, program.entry.unwrap_or(ABSENT));
    word(&mut bytes, program.functions.len() as u32);
    for function in &program.functions {
        word(&mut bytes, function.name.len() as u32);
        bytes.extend(function.name.as_bytes());
        if native {
            bytes.push(match function.abi {
                Abi::Doom => 0,
                Abi::CImport => 1,
                Abi::CExport => 2,
            });
        }
        word(&mut bytes, function.params as u32);
        word(&mut bytes, function.results.len() as u32);
        bytes.extend(function.results.iter().map(|&ty| type_tag(ty)));
        word(&mut bytes, function.registers.len() as u32);
        bytes.extend(function.registers.iter().map(|&ty| type_tag(ty)));
        word(&mut bytes, function.code.len() as u32);
        for instruction in &function.code {
            word(&mut bytes, instruction.span.file.0);
            word(&mut bytes, instruction.span.start);
            word(&mut bytes, instruction.span.end);
            encode_op(&mut bytes, &instruction.op);
            if bytes.len() > MAX_BYTES {
                return Err("bytecode exceeds 32 MiB".into());
            }
        }
    }
    Ok(bytes)
}

fn encode_op(bytes: &mut Vec<u8>, op: &Op) {
    let operator = |op| OPERATORS.iter().position(|&entry| entry == op).unwrap() as u8;
    match *op {
        Op::Load(dest, value) => {
            bytes.push(0);
            word(bytes, dest);
            bytes.push(type_tag(value.ty()));
            match value {
                Value::Bool(value) => bytes.push(u8::from(value)),
                Value::I32(value) => bytes.extend(value.to_le_bytes()),
                Value::I64(value) => bytes.extend(value.to_le_bytes()),
            }
        }
        Op::SimdBinary(dest, op, lhs, rhs) => {
            use crate::ir::SimdOp;
            bytes.extend([
                28,
                match op {
                    SimdOp::Add => 0,
                    SimdOp::And => 1,
                    SimdOp::Or => 2,
                    SimdOp::Xor => 3,
                },
            ]);
            for register in [dest, lhs, rhs] {
                word(bytes, register);
            }
        }
        Op::Copy(dest, src) | Op::Cast(dest, src) => {
            bytes.push(if matches!(op, Op::Copy(..)) { 1 } else { 4 });
            word(bytes, dest);
            word(bytes, src);
        }
        Op::Unary(dest, op, src) => {
            bytes.extend([2, operator(op)]);
            word(bytes, dest);
            word(bytes, src);
        }
        Op::Binary(dest, op, lhs, rhs) => {
            bytes.extend([3, operator(op)]);
            for operand in [dest, lhs, rhs] {
                word(bytes, operand);
            }
        }
        Op::Call(dest, function, ref args) => {
            bytes.push(5);
            word(bytes, dest.unwrap_or(ABSENT));
            word(bytes, function);
            word(bytes, args.len() as u32);
            for &arg in args {
                word(bytes, arg);
            }
        }
        Op::Branch { test, when, target } => {
            bytes.extend([6, u8::from(when)]);
            word(bytes, test);
            word(bytes, target);
        }
        Op::Jump(target) => {
            bytes.push(7);
            word(bytes, target);
        }
        Op::Index {
            dest,
            base,
            length,
            index,
        } => {
            bytes.push(9);
            for operand in [dest, base, length, index] {
                word(bytes, operand);
            }
        }
        Op::OpenStream { dest, path, write } => {
            bytes.push(if write { 39 } else { 38 });
            word(bytes, dest);
            word(bytes, path);
        }
        Op::StreamStatus(dest, stream) => {
            bytes.push(42);
            word(bytes, dest);
            word(bytes, stream);
        }
        Op::ReadChunk {
            dest,
            stream,
            limit,
            output,
        } => {
            bytes.push(43);
            for register in [dest, stream, limit, output] {
                word(bytes, register);
            }
        }
        Op::WriteChunk {
            dest,
            stream,
            input,
            start,
            end,
        } => {
            bytes.push(44);
            for register in [dest, stream, input, start, end] {
                word(bytes, register);
            }
        }
        Op::OpenFile {
            dest,
            ref path,
            write,
        } => {
            bytes.extend([10, u8::from(write)]);
            word(bytes, dest);
            word(bytes, path.len() as u32);
            bytes.extend(path.as_bytes());
        }
        Op::MoveOwner(dest, source) | Op::ReadFile(dest, source) | Op::WriteFile(dest, source) => {
            bytes.push(match op {
                Op::MoveOwner(..) => 11,
                Op::ReadFile(..) => 12,
                _ => 13,
            });
            word(bytes, dest);
            word(bytes, source);
        }
        Op::DropOwner(file) => {
            bytes.push(14);
            word(bytes, file);
        }
        Op::NewBuffer(dest) => {
            bytes.push(15);
            word(bytes, dest);
        }
        Op::PushByte(buffer, src) => {
            bytes.push(16);
            word(bytes, buffer);
            word(bytes, src);
        }
        Op::BufferByte(dest, buffer, index) => {
            bytes.push(17);
            word(bytes, dest);
            word(bytes, buffer);
            word(bytes, index);
        }
        Op::BufferLen(dest, buffer) => {
            bytes.push(18);
            word(bytes, dest);
            word(bytes, buffer);
        }
        Op::ArgumentCount(dest) => {
            bytes.push(26);
            word(bytes, dest);
        }
        Op::Sha256Parts {
            dest,
            input,
            output,
        } => {
            bytes.push(35);
            for register in [dest, input, output] {
                word(bytes, register);
            }
        }
        Op::Sha256Bytes {
            dest,
            input,
            output,
        } => {
            bytes.push(33);
            for register in [dest, input, output] {
                word(bytes, register);
            }
        }
        Op::TryCreateDirectory(dest, path) => {
            bytes.push(37);
            word(bytes, dest);
            word(bytes, path);
        }
        Op::TryListDir { dest, path, output } => {
            bytes.push(34);
            for register in [dest, path, output] {
                word(bytes, register);
            }
        }
        Op::TryCanonicalPath { dest, path, output } => {
            bytes.push(32);
            for register in [dest, path, output] {
                word(bytes, register);
            }
        }
        Op::TryReadFile {
            dest,
            path,
            limit,
            output,
        } => {
            bytes.push(30);
            for register in [dest, path, limit, output] {
                word(bytes, register);
            }
        }
        Op::TryWriteFile { dest, path, input } => {
            bytes.push(31);
            for register in [dest, path, input] {
                word(bytes, register);
            }
        }
        Op::TryReplaceFile { dest, path, input } => {
            bytes.push(36);
            for register in [dest, path, input] {
                word(bytes, register);
            }
        }
        Op::AppendLiteral {
            dest,
            output,
            ref text,
        } => {
            bytes.push(45);
            word(bytes, dest);
            word(bytes, output);
            word(bytes, text.len() as u32);
            bytes.extend(text.as_bytes());
        }
        Op::PrintBytes(buffer) => {
            bytes.push(29);
            word(bytes, buffer);
        }
        Op::PrintLine(ref text) => {
            bytes.push(27);
            word(bytes, text.len() as u32);
            bytes.extend(text.as_bytes());
        }
        Op::Argument(dest, index) => {
            bytes.push(19);
            word(bytes, dest);
            word(bytes, index);
        }
        Op::RuntimePath {
            dest,
            buffer,
            write,
        } => {
            bytes.extend([20, u8::from(write)]);
            word(bytes, dest);
            word(bytes, buffer);
        }
        Op::PushWord(buffer, src) => {
            bytes.push(21);
            word(bytes, buffer);
            word(bytes, src);
        }
        Op::ByteOrEof(dest, buffer, index) => {
            bytes.push(22);
            word(bytes, dest);
            word(bytes, buffer);
            word(bytes, index);
        }
        Op::SetWord(buffer, offset, source) => {
            bytes.push(23);
            word(bytes, buffer);
            word(bytes, offset);
            word(bytes, source);
        }
        Op::Truncate(buffer, length) => {
            bytes.push(24);
            word(bytes, buffer);
            word(bytes, length);
        }
        Op::CanonicalPath(dest, source) => {
            bytes.push(25);
            word(bytes, dest);
            word(bytes, source);
        }
        Op::Return(value) => {
            bytes.push(8);
            word(bytes, value.unwrap_or(ABSENT));
        }
    }
}

pub fn decode(bytes: &[u8]) -> Result<Program, String> {
    decode_stream(bytes, false)
}

pub(crate) fn decode_link_ir(bytes: &[u8]) -> Result<Program, String> {
    decode_stream(bytes, true)
}

fn decode_stream(bytes: &[u8], native: bool) -> Result<Program, String> {
    if bytes.len() > MAX_BYTES {
        return Err("bytecode exceeds 32 MiB".into());
    }
    let bytes = if native {
        bytes
            .strip_prefix(LINK_MAGIC)
            .ok_or("invalid link IR magic")?
    } else {
        bytes.strip_prefix(MAGIC).ok_or("invalid bytecode magic")?
    };
    let mut reader = Reader(bytes);
    let version = reader.word()?;
    if native && !(17..=VERSION).contains(&version) {
        return Err("unsupported link IR version".into());
    }
    let mut entry = match version {
        1 => None,
        2..=VERSION => reader.optional_register()?,
        _ => return Err("unsupported bytecode version".into()),
    };
    let count = reader.count(17)?;
    let mut functions = Vec::new();
    for _ in 0..count {
        let len = reader.count(1)?;
        let name =
            std::str::from_utf8(reader.take(len)?).map_err(|_| "invalid function name encoding")?;
        let mut chars = name.bytes();
        if !chars
            .next()
            .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
            || !chars.all(|b| b.is_ascii_alphanumeric() || b == b'_')
        {
            return Err("invalid bytecode function name".into());
        }
        let abi = if native {
            match reader.byte()? {
                0 => Abi::Doom,
                1 => Abi::CImport,
                2 => Abi::CExport,
                _ => return Err("unknown link IR calling convention".into()),
            }
        } else {
            Abi::Doom
        };
        let params = reader.word()? as usize;
        let results = if version >= 5 {
            let count = reader.count(1)?;
            if count > 64 {
                return Err("result count exceeds bytecode limit".into());
            }
            (0..count)
                .map(|_| reader.ty(version))
                .collect::<Result<Vec<_>, _>>()?
        } else {
            match reader.ty(version)? {
                Type::Void => Vec::new(),
                ty => vec![ty],
            }
        };
        let count = reader.count(1)?;
        let registers = (0..count)
            .map(|_| reader.ty(version))
            .collect::<Result<Vec<_>, _>>()?;
        let count = reader.count(if version == 1 { 13 } else { 17 })?;
        let mut code = Vec::new();
        for _ in 0..count {
            let file = if version == 1 {
                FileId(0)
            } else {
                FileId(reader.word()?)
            };
            let start = reader.word()?;
            let end = reader.word()?;
            if start > end {
                return Err("invalid instruction source range".into());
            }
            let span = Span { file, start, end };
            code.push(Instruction {
                span,
                op: reader.op(version)?,
            });
        }
        functions.push(Function {
            name: name.into(),
            abi,
            registers,
            params,
            results,
            code,
        });
    }
    if !reader.0.is_empty() {
        return Err("trailing bytes in bytecode".into());
    }
    if version == 1 {
        let mut names = std::collections::HashSet::new();
        for (index, function) in functions.iter().enumerate() {
            if !names.insert(&function.name) {
                return Err("duplicate bytecode function name".into());
            }
            if function.name == "main" {
                entry = Some(index as u32);
            }
        }
    }
    let program = Program { functions, entry };
    verify(&program)?;
    Ok(program)
}

struct Reader<'a>(&'a [u8]);

impl<'a> Reader<'a> {
    fn take(&mut self, len: usize) -> Result<&'a [u8], &'static str> {
        let bytes = self.0.get(..len).ok_or("truncated bytecode")?;
        self.0 = &self.0[len..];
        Ok(bytes)
    }

    fn array<const N: usize>(&mut self) -> Result<[u8; N], &'static str> {
        Ok(self.take(N)?.try_into().unwrap())
    }

    fn byte(&mut self) -> Result<u8, &'static str> {
        Ok(self.array::<1>()?[0])
    }
    fn word(&mut self) -> Result<u32, &'static str> {
        Ok(u32::from_le_bytes(self.array()?))
    }

    fn count(&mut self, min_size: usize) -> Result<usize, &'static str> {
        let count = self.word()? as usize;
        if count > self.0.len() / min_size {
            return Err("bytecode count exceeds remaining input");
        }
        Ok(count)
    }

    fn ty(&mut self, version: u32) -> Result<Type, &'static str> {
        match self.byte()? {
            0 => Ok(Type::Void),
            1 => Ok(Type::Bool),
            2 => Ok(Type::I32),
            3 => Ok(Type::I64),
            4 if version >= 4 => Ok(Type::File),
            5 if version >= 6 => Ok(Type::Buffer),
            6 if version >= 8 => Ok(Type::BufferRef),
            7 if version >= 9 => Ok(Type::BufferMut),
            9 if version >= 23 => Ok(Type::FileStream),
            _ => Err("unknown bytecode type"),
        }
    }

    fn boolean(&mut self) -> Result<bool, &'static str> {
        match self.byte()? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err("invalid bytecode boolean"),
        }
    }

    fn operator(&mut self) -> Result<Kind, &'static str> {
        OPERATORS
            .get(self.byte()? as usize)
            .copied()
            .ok_or("unknown bytecode operator")
    }

    fn optional_register(&mut self) -> Result<Option<u32>, &'static str> {
        let value = self.word()?;
        Ok((value != ABSENT).then_some(value))
    }

    fn op(&mut self, version: u32) -> Result<Op, &'static str> {
        let opcode = self.byte()?;
        Ok(match opcode {
            0 => {
                let dest = self.word()?;
                let value = match self.ty(version)? {
                    Type::Bool => Value::Bool(self.boolean()?),
                    Type::I32 => Value::I32(i32::from_le_bytes(self.array()?)),
                    Type::I64 => Value::I64(i64::from_le_bytes(self.array()?)),
                    _ => return Err("invalid bytecode constant type"),
                };
                Op::Load(dest, value)
            }
            1 => Op::Copy(self.word()?, self.word()?),
            2 => {
                let op = self.operator()?;
                Op::Unary(self.word()?, op, self.word()?)
            }
            3 => {
                let op = self.operator()?;
                Op::Binary(self.word()?, op, self.word()?, self.word()?)
            }
            4 => Op::Cast(self.word()?, self.word()?),
            5 => {
                let dest = self.optional_register()?;
                let function = self.word()?;
                let count = self.count(4)?;
                let args = (0..count)
                    .map(|_| self.word())
                    .collect::<Result<Vec<_>, _>>()?;
                Op::Call(dest, function, args)
            }
            6 => Op::Branch {
                when: self.boolean()?,
                test: self.word()?,
                target: self.word()?,
            },
            7 => Op::Jump(self.word()?),
            8 => Op::Return(self.optional_register()?),
            9 if version >= 3 => Op::Index {
                dest: self.word()?,
                base: self.word()?,
                length: self.word()?,
                index: self.word()?,
            },
            10 if version >= 4 => {
                let write = self.boolean()?;
                let dest = self.word()?;
                let len = self.count(1)?;
                if len > 4096 {
                    return Err("file path exceeds the bytecode limit");
                }
                let path = std::str::from_utf8(self.take(len)?)
                    .map_err(|_| "invalid file path encoding")?;
                Op::OpenFile {
                    dest,
                    path: path.into(),
                    write,
                }
            }
            11 if version >= 4 => Op::MoveOwner(self.word()?, self.word()?),
            12 if version >= 4 => Op::ReadFile(self.word()?, self.word()?),
            13 if version >= 4 => Op::WriteFile(self.word()?, self.word()?),
            14 if version >= 4 => Op::DropOwner(self.word()?),
            15 if version >= 6 => Op::NewBuffer(self.word()?),
            16 if version >= 6 => Op::PushByte(self.word()?, self.word()?),
            17 if version >= 6 => Op::BufferByte(self.word()?, self.word()?, self.word()?),
            18 if version >= 6 => Op::BufferLen(self.word()?, self.word()?),
            19 if version >= 7 => Op::Argument(self.word()?, self.word()?),
            20 if version >= 7 => {
                let write = self.boolean()?;
                Op::RuntimePath {
                    dest: self.word()?,
                    buffer: self.word()?,
                    write,
                }
            }
            21 if version >= 10 => Op::PushWord(self.word()?, self.word()?),
            22 if version >= 10 => Op::ByteOrEof(self.word()?, self.word()?, self.word()?),
            23 if version >= 11 => Op::SetWord(self.word()?, self.word()?, self.word()?),
            24 if version >= 11 => Op::Truncate(self.word()?, self.word()?),
            25 if version >= 12 => Op::CanonicalPath(self.word()?, self.word()?),
            26 if version >= 13 => Op::ArgumentCount(self.word()?),
            27 if version >= 13 => {
                let len = self.word()? as usize;
                if len > 4096 {
                    return Err("println literal exceeds the bytecode limit");
                }
                let text =
                    std::str::from_utf8(self.take(len)?).map_err(|_| "invalid println encoding")?;
                Op::PrintLine(text.into())
            }
            29 if version >= 15 => Op::PrintBytes(self.word()?),
            45 if version >= 24 => {
                let dest = self.word()?;
                let output = self.word()?;
                let size = self.word()? as usize;
                if size > 4096 {
                    return Err("string literal exceeds 4096 bytes");
                }
                let text =
                    std::str::from_utf8(self.take(size)?).map_err(|_| "invalid literal UTF-8")?;
                Op::AppendLiteral {
                    dest,
                    output,
                    text: text.into(),
                }
            }
            28 if version >= 14 => {
                use crate::ir::SimdOp;
                let op = match self.byte()? {
                    0 => SimdOp::Add,
                    1 => SimdOp::And,
                    2 => SimdOp::Or,
                    3 => SimdOp::Xor,
                    _ => return Err("unknown SIMD operation"),
                };
                Op::SimdBinary(self.word()?, op, self.word()?, self.word()?)
            }
            30 if version >= 16 => Op::TryReadFile {
                dest: self.word()?,
                path: self.word()?,
                limit: self.word()?,
                output: self.word()?,
            },
            31 if version >= 16 => Op::TryWriteFile {
                dest: self.word()?,
                path: self.word()?,
                input: self.word()?,
            },
            32 if version >= 17 => Op::TryCanonicalPath {
                dest: self.word()?,
                path: self.word()?,
                output: self.word()?,
            },
            33 if version >= 18 => Op::Sha256Bytes {
                dest: self.word()?,
                input: self.word()?,
                output: self.word()?,
            },
            34 if version >= 19 => Op::TryListDir {
                dest: self.word()?,
                path: self.word()?,
                output: self.word()?,
            },
            35 if version >= 20 => Op::Sha256Parts {
                dest: self.word()?,
                input: self.word()?,
                output: self.word()?,
            },
            36 if version >= 21 => Op::TryReplaceFile {
                dest: self.word()?,
                path: self.word()?,
                input: self.word()?,
            },
            37 if version >= 22 => Op::TryCreateDirectory(self.word()?, self.word()?),
            38 | 39 if version >= 23 => Op::OpenStream {
                dest: self.word()?,
                path: self.word()?,
                write: opcode == 39,
            },
            42 if version >= 23 => Op::StreamStatus(self.word()?, self.word()?),
            43 if version >= 23 => Op::ReadChunk {
                dest: self.word()?,
                stream: self.word()?,
                limit: self.word()?,
                output: self.word()?,
            },
            44 if version >= 23 => Op::WriteChunk {
                dest: self.word()?,
                stream: self.word()?,
                input: self.word()?,
                start: self.word()?,
                end: self.word()?,
            },
            _ => return Err("unknown bytecode opcode"),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ir::lower, semantic::check, source::Sources, vm::run};
    use std::path::Path;

    #[test]
    fn reads_legacy_v1_artifacts() {
        let bytes = [
            b'D', b'V', b'M', 0, 1, 0, 0, 0, // Header
            1, 0, 0, 0, // Function count
            4, 0, 0, 0, b'm', b'a', b'i', b'n', 0, 0, 0, 0, 2, // Parameters and i32 return
            1, 0, 0, 0, 2, // One i32 register
            2, 0, 0, 0, // Two instructions
            0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 55, 0, 0, 0, // Load 55
            1, 0, 0, 0, 2, 0, 0, 0, 8, 0, 0, 0, 0, // Return
        ];
        assert_eq!(run(&decode(&bytes).unwrap()).unwrap(), 55);
    }

    #[test]
    fn rejects_invalid_native_link_signatures_and_abi_tags() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                std::path::Path::new("foreign.dm"),
                r#"extern "C" { function f(n: i32): i32; }"#.into(),
            )
            .unwrap();
        let mut program = lower(&check(source).unwrap());
        let mut bytes = encode_link_ir(&program).unwrap();
        assert!(decode_link_ir(&bytes).is_ok());
        bytes[21] = 255; // Header, name length, and the one-byte name precede the ABI.
        assert_eq!(
            decode_link_ir(&bytes).unwrap_err(),
            "unknown link IR calling convention"
        );
        program.functions[0].registers[0] = Type::Bool;
        let malformed = encode_stream(&program, true).unwrap();
        assert!(
            decode_link_ir(&malformed)
                .unwrap_err()
                .contains("invalid C signature")
        );
    }

    #[test]
    fn round_trips_and_rejects_malformed_artifacts() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("fibonacci.dm"),
                include_str!("../../../examples/fibonacci.dm").into(),
            )
            .unwrap();
        let program = lower(&check(source).unwrap());
        let bytes = encode(&program).unwrap();
        let decoded = decode(&bytes).unwrap();
        assert_eq!(decoded.dump(), program.dump());
        assert_eq!(encode(&decoded).unwrap(), bytes);
        assert_eq!(run(&decoded).unwrap(), 55);
        for end in 0..bytes.len() {
            assert!(decode(&bytes[..end]).is_err());
        }
        let mut with_trailer = bytes.clone();
        with_trailer.push(0);
        assert!(decode(&with_trailer).is_err());
        let mut bad_version = bytes;
        bad_version[4..8].copy_from_slice(&(VERSION + 1).to_le_bytes());
        assert!(decode(&bad_version).is_err());
    }
}
