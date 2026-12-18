//! Versioned little-endian wire representation of the register instruction set.

use crate::{
    ir::{Function, Instruction, Op, Program, Value},
    lexer::Kind::{self, *},
    semantic::Type,
    source::{FileId, Span},
    syntax::Abi,
    verify::{verify, verify_portable},
};

const HEADER: &[u8] = b"DVM\0\x01\0\0\0";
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
    }
}

fn word(bytes: &mut Vec<u8>, value: u32) {
    bytes.extend(value.to_le_bytes());
}

pub fn encode(program: &Program) -> Result<Vec<u8>, String> {
    verify_portable(program)?;
    let mut bytes = HEADER.to_vec();
    word(&mut bytes, program.functions.len() as u32);
    for function in &program.functions {
        word(&mut bytes, function.name.len() as u32);
        bytes.extend(function.name.as_bytes());
        word(&mut bytes, function.params as u32);
        bytes.push(type_tag(function.result));
        word(&mut bytes, function.registers.len() as u32);
        bytes.extend(function.registers.iter().map(|&ty| type_tag(ty)));
        word(&mut bytes, function.code.len() as u32);
        for instruction in &function.code {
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
        Op::Return(value) => {
            bytes.push(8);
            word(bytes, value.unwrap_or(ABSENT));
        }
    }
}

pub fn decode(bytes: &[u8]) -> Result<Program, String> {
    if bytes.len() > MAX_BYTES {
        return Err("bytecode exceeds 32 MiB".into());
    }
    let bytes = bytes
        .strip_prefix(HEADER)
        .ok_or("invalid bytecode magic or unsupported version")?;
    let mut reader = Reader(bytes);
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
        let params = reader.word()? as usize;
        let result = reader.ty()?;
        let count = reader.count(1)?;
        let registers = (0..count)
            .map(|_| reader.ty())
            .collect::<Result<Vec<_>, _>>()?;
        let count = reader.count(13)?;
        let mut code = Vec::new();
        for _ in 0..count {
            let start = reader.word()?;
            let end = reader.word()?;
            if start > end {
                return Err("invalid instruction source range".into());
            }
            let span = Span {
                file: FileId(0),
                start,
                end,
            };
            code.push(Instruction {
                span,
                op: reader.op()?,
            });
        }
        functions.push(Function {
            name: name.into(),
            abi: Abi::Doom,
            registers,
            params,
            result,
            code,
        });
    }
    if !reader.0.is_empty() {
        return Err("trailing bytes in bytecode".into());
    }
    let mut names = std::collections::HashSet::new();
    if functions
        .iter()
        .any(|function| !names.insert(&function.name))
    {
        return Err("duplicate bytecode function name".into());
    }
    let program = Program { functions };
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

    fn ty(&mut self) -> Result<Type, &'static str> {
        match self.byte()? {
            0 => Ok(Type::Void),
            1 => Ok(Type::Bool),
            2 => Ok(Type::I32),
            3 => Ok(Type::I64),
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

    fn op(&mut self) -> Result<Op, &'static str> {
        Ok(match self.byte()? {
            0 => {
                let dest = self.word()?;
                let value = match self.ty()? {
                    Type::Bool => Value::Bool(self.boolean()?),
                    Type::I32 => Value::I32(i32::from_le_bytes(self.array()?)),
                    Type::I64 => Value::I64(i64::from_le_bytes(self.array()?)),
                    Type::Void => return Err("void bytecode constant"),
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
        bad_version[4] = 2;
        assert!(decode(&bad_version).is_err());
    }
}
