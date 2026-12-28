//! Typed register IR with explicit branches and source spans.

use crate::{
    lexer::Kind::{self, *},
    semantic::{Checked, Resolution, Type},
    source::Span,
    syntax::{Abi, NodeId, NodeKind},
};

pub(crate) type Register = u32;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Value {
    I32(i32),
    I64(i64),
    Bool(bool),
}

impl Value {
    pub(crate) fn ty(self) -> Type {
        match self {
            Self::I32(_) => Type::I32,
            Self::I64(_) => Type::I64,
            Self::Bool(_) => Type::Bool,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SimdOp {
    Add,
    And,
    Or,
    Xor,
}

#[derive(Clone, Debug)]
pub(crate) enum Op {
    Load(Register, Value),
    Copy(Register, Register),
    Unary(Register, Kind, Register),
    Binary(Register, Kind, Register, Register),
    Cast(Register, Register),
    SimdBinary(Register, SimdOp, Register, Register),
    Index {
        dest: Register,
        base: Register,
        length: u32,
        index: Register,
    },
    OpenFile {
        dest: Register,
        path: String,
        write: bool,
    },
    MoveOwner(Register, Register),
    ReadFile(Register, Register),
    OpenStream {
        dest: Register,
        path: Register,
        write: bool,
    },
    StreamStatus(Register, Register),
    ReadChunk {
        dest: Register,
        stream: Register,
        limit: Register,
        output: Register,
    },
    WriteChunk {
        dest: Register,
        stream: Register,
        input: Register,
        start: Register,
        end: Register,
    },
    WriteFile(Register, Register),
    Sha256Parts {
        dest: Register,
        input: Register,
        output: Register,
    },
    Sha256Bytes {
        dest: Register,
        input: Register,
        output: Register,
    },
    TryCreateDirectory(Register, Register),
    TryListDir {
        dest: Register,
        path: Register,
        output: Register,
    },
    TryCanonicalPath {
        dest: Register,
        path: Register,
        output: Register,
    },
    TryReadFile {
        dest: Register,
        path: Register,
        limit: Register,
        output: Register,
    },
    TryWriteFile {
        dest: Register,
        path: Register,
        input: Register,
    },
    TryReplaceFile {
        dest: Register,
        path: Register,
        input: Register,
    },
    DropOwner(Register),
    NewBuffer(Register),
    Argument(Register, Register),
    ArgumentCount(Register),
    PrintLine(String),
    PrintBytes(Register),
    AppendLiteral {
        dest: Register,
        output: Register,
        text: String,
    },
    CanonicalPath(Register, Register),
    RuntimePath {
        dest: Register,
        buffer: Register,
        write: bool,
    },
    PushByte(Register, Register),
    PushWord(Register, Register),
    SetWord(Register, Register, Register),
    Truncate(Register, Register),
    ByteOrEof(Register, Register, Register),
    BufferByte(Register, Register, Register),
    BufferLen(Register, Register),
    Call(Option<Register>, u32, Vec<Register>),
    Branch {
        test: Register,
        when: bool,
        target: u32,
    },
    Jump(u32),
    Return(Option<Register>),
}

#[derive(Clone, Debug)]
pub(crate) struct Instruction {
    pub span: Span,
    pub op: Op,
}

#[derive(Debug)]
pub(crate) struct Function {
    pub name: String,
    pub abi: Abi,
    pub registers: Vec<Type>,
    pub params: usize,
    pub results: Vec<Type>,
    pub code: Vec<Instruction>,
}

#[derive(Debug)]
pub struct Program {
    pub(crate) functions: Vec<Function>,
    pub(crate) entry: Option<u32>,
}

impl Program {
    pub fn dump(&self) -> String {
        use std::fmt::Write;
        let mut output = String::new();
        for (index, function) in self.functions.iter().enumerate() {
            write!(
                output,
                "function {index} {}({:?}): ",
                function.name,
                &function.registers[..function.params]
            )
            .unwrap();
            match function.results.as_slice() {
                [] => writeln!(output, "Void").unwrap(),
                [ty] => writeln!(output, "{ty:?}").unwrap(),
                types => writeln!(output, "{types:?}").unwrap(),
            }
            if function.abi != Abi::Doom {
                writeln!(output, "  ABI {:?}", function.abi).unwrap();
            }
            writeln!(output, "  registers {:?}", function.registers).unwrap();
            for (pc, instruction) in function.code.iter().enumerate() {
                match instruction.op {
                    Op::Branch { test, when, target } => {
                        write!(output, "  {pc:04} Branch {test} {when} {target}").unwrap();
                    }
                    _ => write!(output, "  {pc:04} {:?}", instruction.op).unwrap(),
                }
                writeln!(
                    output,
                    " @{}:{}..{}",
                    instruction.span.file.0, instruction.span.start, instruction.span.end
                )
                .unwrap();
            }
        }
        output
    }
}

pub fn lower(checked: &Checked) -> Program {
    // Use serial lowering for small projects and cap worker memory for large ones.
    let available = std::thread::available_parallelism().map_or(1, |count| count.get());
    let workers = available
        .min(8)
        .min(checked.functions.len().div_ceil(32))
        .max(1);
    lower_with_workers(checked, workers)
}

fn lower_with_workers(checked: &Checked, workers: usize) -> Program {
    let lower_chunk = |chunk: &[crate::semantic::Function]| {
        chunk
            .iter()
            .map(|function| lower_function(checked, function))
            .collect::<Vec<_>>()
    };
    let functions = if workers <= 1 || checked.functions.len() <= 1 {
        lower_chunk(&checked.functions)
    } else {
        std::thread::scope(|scope| {
            let chunk_size = checked.functions.len().div_ceil(workers);
            let mut chunks = Vec::new();
            for chunk in checked.functions.chunks(chunk_size) {
                let worker =
                    std::thread::Builder::new().spawn_scoped(scope, move || lower_chunk(chunk));
                chunks.push(match worker {
                    Ok(worker) => Ok(worker),
                    Err(_) => Err(lower_chunk(chunk)),
                });
            }
            chunks
                .into_iter()
                .flat_map(|chunk| match chunk {
                    Ok(worker) => worker.join().expect("function lowering worker panicked"),
                    Err(functions) => functions,
                })
                .collect()
        })
    };
    Program {
        functions,
        entry: checked.entry,
    }
}

fn lower_function(checked: &Checked, function: &crate::semantic::Function) -> Function {
    let mut lower = Lower {
        checked,
        checked_function: function,
        loops: Vec::new(),
        function: Function {
            name: function.name.clone(),
            abi: function.abi,
            registers: function.locals.clone(),
            params: function
                .params
                .iter()
                .map(|&ty| width(checked, ty) as usize)
                .sum(),
            results: match function.result {
                Type::Void => Vec::new(),
                Type::I32x4 => vec![Type::I32; 4],
                Type::Struct(index) => checked.structs[index as usize]
                    .fields
                    .iter()
                    .map(|(_, ty)| *ty)
                    .collect(),
                ty => vec![ty],
            },
            code: Vec::new(),
        },
    };
    if let Some(body) = function.body
        && !lower.statement(body)
    {
        lower.emit(body, Op::Return(None));
    }
    lower.function
}

fn width(checked: &Checked, ty: Type) -> u32 {
    match ty {
        Type::Struct(index) => checked.structs[index as usize].fields.len() as u32,
        Type::Void => 0,
        Type::I32x4 => 4,
        _ => 1,
    }
}

struct Loop {
    header: u32,
    exits: Vec<usize>,
}

struct Lower<'a> {
    checked: &'a Checked,
    checked_function: &'a crate::semantic::Function,
    function: Function,
    loops: Vec<Loop>,
}

impl Lower<'_> {
    fn register(&mut self, ty: Type) -> Register {
        let register = self.function.registers.len() as Register;
        self.function.registers.push(ty);
        register
    }

    fn slots(&mut self, ty: Type) -> Option<Register> {
        match ty {
            Type::Void => None,
            Type::I32x4 => {
                let start = self.function.registers.len() as Register;
                self.function.registers.extend([Type::I32; 4]);
                Some(start)
            }
            Type::Struct(index) => {
                let start = self.function.registers.len() as Register;
                self.function.registers.extend(
                    self.checked.structs[index as usize]
                        .fields
                        .iter()
                        .map(|(_, ty)| *ty),
                );
                Some(start)
            }
            _ => Some(self.register(ty)),
        }
    }

    fn copy(&mut self, id: NodeId, ty: Type, dest: Register, src: Register) {
        for offset in 0..width(self.checked, ty) {
            self.emit(id, Op::Copy(dest + offset, src + offset));
        }
    }

    fn emit(&mut self, id: NodeId, op: Op) -> usize {
        let index = self.function.code.len();
        self.function.code.push(Instruction {
            span: self.checked.tree.node(id).span,
            op,
        });
        index
    }

    fn patch(&mut self, index: usize) {
        let destination = self.function.code.len() as u32;
        match &mut self.function.code[index].op {
            Op::Branch { target, .. } | Op::Jump(target) => *target = destination,
            _ => unreachable!(),
        }
    }

    fn statement(&mut self, id: NodeId) -> bool {
        let tree = &self.checked.tree;
        match &tree.node(id).kind {
            NodeKind::Block(children) => {
                for &child in tree.children(children) {
                    if self.statement(child) {
                        return true;
                    }
                }
                self.close_files(id);
            }
            NodeKind::Binding { init, .. } => {
                let info = self.checked_function.info(id);
                let Resolution::Local(slot) = info.resolution else {
                    unreachable!()
                };
                if info.ty.owned() {
                    let op = match self.checked_function.info(*init).resolution {
                        Resolution::OpenFile { path, write } => Op::OpenFile {
                            dest: slot,
                            path: self.checked.literals[path as usize].clone(),
                            write,
                        },
                        Resolution::OpenStream { path, write } => Op::OpenStream {
                            dest: slot,
                            path,
                            write,
                        },
                        Resolution::NewBuffer => Op::NewBuffer(slot),
                        Resolution::CanonicalPath(path) => Op::CanonicalPath(slot, path),
                        Resolution::Argument => {
                            let NodeKind::Call(_, args) = &tree.node(*init).kind else {
                                unreachable!()
                            };
                            Op::Argument(slot, self.value(tree.children(args)[0]))
                        }
                        Resolution::RuntimePath { buffer, write } => Op::RuntimePath {
                            dest: slot,
                            buffer,
                            write,
                        },
                        Resolution::MoveOwner(source) => Op::MoveOwner(slot, source),
                        _ => unreachable!(),
                    };
                    self.emit(*init, op);
                } else if let NodeKind::Array(elements) = &tree.node(*init).kind {
                    for (offset, &element) in tree.children(elements).iter().enumerate() {
                        let value = self.value(element);
                        self.emit(element, Op::Copy(slot + offset as u32, value));
                    }
                } else if !matches!(info.ty, Type::Slice(_)) {
                    let value = self.value(*init);
                    self.copy(id, info.ty, slot, value);
                }
            }
            NodeKind::If { condition, yes, no } => {
                let test = self.value(*condition);
                let branch = self.emit(
                    id,
                    Op::Branch {
                        test,
                        when: false,
                        target: 0,
                    },
                );
                let yes_returns = self.statement(*yes);
                if let Some(no) = no {
                    let end = (!yes_returns).then(|| self.emit(id, Op::Jump(0)));
                    self.patch(branch);
                    let no_returns = self.statement(*no);
                    if let Some(end) = end {
                        self.patch(end);
                    }
                    return yes_returns && no_returns;
                }
                self.patch(branch);
            }
            NodeKind::While { condition, body } => {
                let header = self.function.code.len() as u32;
                let test = self.value(*condition);
                let branch = self.emit(
                    id,
                    Op::Branch {
                        test,
                        when: false,
                        target: 0,
                    },
                );
                self.loops.push(Loop {
                    header,
                    exits: Vec::new(),
                });
                if !self.statement(*body) {
                    self.emit(id, Op::Jump(header));
                }
                for exit in self.loops.pop().unwrap().exits {
                    self.patch(exit);
                }
                self.patch(branch);
            }
            NodeKind::Break | NodeKind::Continue => {
                self.close_files(id);
                if matches!(tree.node(id).kind, NodeKind::Break) {
                    let exit = self.emit(id, Op::Jump(0));
                    self.loops.last_mut().unwrap().exits.push(exit);
                } else {
                    self.emit(id, Op::Jump(self.loops.last().unwrap().header));
                }
                return true;
            }
            NodeKind::Return(value) => {
                let value = value.map(|child| self.value(child));
                self.close_files(id);
                self.emit(id, Op::Return(value));
                return true;
            }
            NodeKind::Expression(child) => {
                self.expression(*child);
            }
            _ => unreachable!(),
        }
        false
    }

    fn close_files(&mut self, id: NodeId) {
        if let Some(slots) = self.checked_function.drops.get(&id) {
            for &slot in slots {
                self.emit(id, Op::DropOwner(slot));
            }
        }
    }

    fn value(&mut self, id: NodeId) -> Register {
        self.expression(id).expect("checked value expression")
    }

    fn expression(&mut self, id: NodeId) -> Option<Register> {
        let info = self.checked_function.info(id);
        if let Resolution::Integer(value) = info.resolution {
            let dest = self.register(info.ty);
            let value = match info.ty {
                Type::I32 => Value::I32(i32::try_from(value).unwrap()),
                Type::I64 => Value::I64(value),
                _ => unreachable!(),
            };
            self.emit(id, Op::Load(dest, value));
            return Some(dest);
        }
        let tree = &self.checked.tree;
        let dest = self.slots(info.ty);
        let op = match &tree.node(id).kind {
            NodeKind::Boolean(value) => Op::Load(dest.unwrap(), Value::Bool(*value)),
            NodeKind::Name => {
                let Resolution::Local(slot) = info.resolution else {
                    unreachable!()
                };
                self.copy(id, info.ty, dest.unwrap(), slot);
                return dest;
            }
            NodeKind::Construct(_, fields) => {
                for &field in tree.children(fields) {
                    let NodeKind::FieldInit { value, .. } = tree.node(field).kind else {
                        unreachable!()
                    };
                    let Resolution::Field(offset) = self.checked_function.info(field).resolution
                    else {
                        unreachable!()
                    };
                    let value = self.value(value);
                    self.emit(field, Op::Copy(dest.unwrap() + offset, value));
                }
                return dest;
            }
            NodeKind::Index(_, index) => {
                let Resolution::Index { base, length } = info.resolution else {
                    unreachable!()
                };
                Op::Index {
                    dest: dest.unwrap(),
                    base,
                    length,
                    index: self.value(*index),
                }
            }
            NodeKind::Member(base, _) => {
                let Resolution::Field(offset) = info.resolution else {
                    unreachable!()
                };
                Op::Copy(dest.unwrap(), self.value(*base) + offset)
            }
            NodeKind::Unary(operator, child) => {
                Op::Unary(dest.unwrap(), *operator, self.value(*child))
            }
            NodeKind::Binary(Equal, _, rhs) => {
                let Resolution::Local(slot) = info.resolution else {
                    unreachable!()
                };
                let source = self.value(*rhs);
                self.copy(id, info.ty, slot, source);
                self.copy(id, info.ty, dest.unwrap(), source);
                return dest;
            }
            NodeKind::Binary(operator @ (AndAnd | OrOr), lhs, rhs) => {
                let dest = dest.unwrap();
                let left = self.value(*lhs);
                self.emit(id, Op::Copy(dest, left));
                let branch = self.emit(
                    id,
                    Op::Branch {
                        test: left,
                        when: *operator == OrOr,
                        target: 0,
                    },
                );
                let right = self.value(*rhs);
                self.emit(id, Op::Copy(dest, right));
                self.patch(branch);
                return Some(dest);
            }
            NodeKind::Binary(operator, lhs, rhs) => {
                Op::Binary(dest.unwrap(), *operator, self.value(*lhs), self.value(*rhs))
            }
            NodeKind::Cast(child, _) => Op::Cast(dest.unwrap(), self.value(*child)),
            NodeKind::Call(_, args) => {
                match info.resolution {
                    Resolution::SimdMake => {
                        for (lane, &arg) in tree.children(args).iter().enumerate() {
                            let value = self.value(arg);
                            self.emit(arg, Op::Copy(dest.unwrap() + lane as u32, value));
                        }
                        return dest;
                    }
                    Resolution::SimdLane => {
                        let args = tree.children(args);
                        let base = self.value(args[0]);
                        let index = self.value(args[1]);
                        self.emit(
                            id,
                            Op::Index {
                                dest: dest.unwrap(),
                                base,
                                length: 4,
                                index,
                            },
                        );
                        return dest;
                    }
                    Resolution::SimdBinary(op) => {
                        let args = tree.children(args);
                        let lhs = self.value(args[0]);
                        let rhs = self.value(args[1]);
                        self.emit(id, Op::SimdBinary(dest.unwrap(), op, lhs, rhs));
                        return dest;
                    }
                    Resolution::SetWord(slot) => {
                        let args = tree.children(args);
                        let offset = self.value(args[1]);
                        let value = self.value(args[2]);
                        self.emit(id, Op::SetWord(slot, offset, value));
                        return None;
                    }
                    Resolution::Truncate(slot) => {
                        let length = self.value(tree.children(args)[1]);
                        self.emit(id, Op::Truncate(slot, length));
                        return None;
                    }
                    Resolution::PushByte(slot) | Resolution::PushWord(slot) => {
                        let value = self.value(tree.children(args)[1]);
                        let op = if matches!(info.resolution, Resolution::PushWord(_)) {
                            Op::PushWord(slot, value)
                        } else {
                            Op::PushByte(slot, value)
                        };
                        self.emit(id, op);
                        return None;
                    }
                    Resolution::BufferByte(slot) | Resolution::ByteOrEof(slot) => {
                        let index = self.value(tree.children(args)[1]);
                        let op = if matches!(info.resolution, Resolution::ByteOrEof(_)) {
                            Op::ByteOrEof(dest.unwrap(), slot, index)
                        } else {
                            Op::BufferByte(dest.unwrap(), slot, index)
                        };
                        self.emit(id, op);
                        return dest;
                    }
                    Resolution::BufferLen(slot) => {
                        self.emit(id, Op::BufferLen(dest.unwrap(), slot));
                        return dest;
                    }
                    Resolution::StreamStatus(stream) => {
                        self.emit(id, Op::StreamStatus(dest.unwrap(), stream));
                        return dest;
                    }
                    Resolution::ReadChunk { stream, output } => {
                        let limit = self.value(tree.children(args)[1]);
                        self.emit(
                            id,
                            Op::ReadChunk {
                                dest: dest.unwrap(),
                                stream,
                                limit,
                                output,
                            },
                        );
                        return dest;
                    }
                    Resolution::WriteChunk { stream, input } => {
                        let start = self.value(tree.children(args)[2]);
                        let end = self.value(tree.children(args)[3]);
                        self.emit(
                            id,
                            Op::WriteChunk {
                                dest: dest.unwrap(),
                                stream,
                                input,
                                start,
                                end,
                            },
                        );
                        return dest;
                    }
                    Resolution::ReadFile(slot) => {
                        self.emit(id, Op::ReadFile(dest.unwrap(), slot));
                        return dest;
                    }
                    Resolution::Sha256Parts { input, output } => {
                        self.emit(
                            id,
                            Op::Sha256Parts {
                                dest: dest.unwrap(),
                                input,
                                output,
                            },
                        );
                        return dest;
                    }
                    Resolution::Sha256Bytes { input, output } => {
                        self.emit(
                            id,
                            Op::Sha256Bytes {
                                dest: dest.unwrap(),
                                input,
                                output,
                            },
                        );
                        return dest;
                    }
                    Resolution::TryCreateDirectory(path) => {
                        self.emit(id, Op::TryCreateDirectory(dest.unwrap(), path));
                        return dest;
                    }
                    Resolution::TryListDir { path, output } => {
                        self.emit(
                            id,
                            Op::TryListDir {
                                dest: dest.unwrap(),
                                path,
                                output,
                            },
                        );
                        return dest;
                    }
                    Resolution::TryCanonicalPath { path, output } => {
                        self.emit(
                            id,
                            Op::TryCanonicalPath {
                                dest: dest.unwrap(),
                                path,
                                output,
                            },
                        );
                        return dest;
                    }
                    Resolution::TryReadFile { path, output } => {
                        let limit = self.value(tree.children(args)[1]);
                        self.emit(
                            id,
                            Op::TryReadFile {
                                dest: dest.unwrap(),
                                path,
                                limit,
                                output,
                            },
                        );
                        return dest;
                    }
                    Resolution::TryWriteFile { path, input } => {
                        self.emit(
                            id,
                            Op::TryWriteFile {
                                dest: dest.unwrap(),
                                path,
                                input,
                            },
                        );
                        return dest;
                    }
                    Resolution::TryReplaceFile { path, input } => {
                        self.emit(
                            id,
                            Op::TryReplaceFile {
                                dest: dest.unwrap(),
                                path,
                                input,
                            },
                        );
                        return dest;
                    }
                    Resolution::ArgumentCount => {
                        self.emit(id, Op::ArgumentCount(dest.unwrap()));
                        return dest;
                    }
                    Resolution::AppendLiteral { output, literal } => {
                        self.emit(
                            id,
                            Op::AppendLiteral {
                                dest: dest.unwrap(),
                                output,
                                text: self.checked.literals[literal as usize].clone(),
                            },
                        );
                        return dest;
                    }
                    Resolution::PrintBytes(slot) => {
                        self.emit(id, Op::PrintBytes(slot));
                        return None;
                    }
                    Resolution::PrintLine(index) => {
                        self.emit(
                            id,
                            Op::PrintLine(self.checked.literals[index as usize].clone()),
                        );
                        return None;
                    }
                    Resolution::WriteFile(slot) => {
                        let value = self.value(tree.children(args)[1]);
                        self.emit(id, Op::WriteFile(slot, value));
                        return None;
                    }
                    _ => {}
                }
                let Resolution::Function(function) = info.resolution else {
                    unreachable!()
                };
                let args = tree
                    .children(args)
                    .iter()
                    .flat_map(|&arg| {
                        let info = self.checked_function.info(arg);
                        let start = if info.ty.borrowed_buffer() {
                            let Resolution::Local(slot) = info.resolution else {
                                unreachable!()
                            };
                            slot
                        } else {
                            self.value(arg)
                        };
                        start..start + width(self.checked, info.ty)
                    })
                    .collect();
                Op::Call(dest, function, args)
            }
            _ => unreachable!(),
        };
        self.emit(id, op);
        dest
    }
}

pub(crate) fn unary(op: Kind, value: Value) -> Result<Value, &'static str> {
    match (op, value) {
        (Bang, Value::Bool(value)) => Ok(Value::Bool(!value)),
        (Minus, Value::I32(value)) => value
            .checked_neg()
            .map(Value::I32)
            .ok_or("integer arithmetic overflow"),
        (Minus, Value::I64(value)) => value
            .checked_neg()
            .map(Value::I64)
            .ok_or("integer arithmetic overflow"),
        _ => unreachable!(),
    }
}

pub(crate) fn binary(op: Kind, lhs: Value, rhs: Value) -> Result<Value, &'static str> {
    macro_rules! integer {
        ($lhs:ident, $rhs:ident, $variant:ident) => {
            match op {
                Less => Ok(Value::Bool($lhs < $rhs)),
                LessEqual => Ok(Value::Bool($lhs <= $rhs)),
                Greater => Ok(Value::Bool($lhs > $rhs)),
                GreaterEqual => Ok(Value::Bool($lhs >= $rhs)),
                Slash | Percent if $rhs == 0 => Err("division by zero"),
                _ => match op {
                    Plus => $lhs.checked_add($rhs),
                    Minus => $lhs.checked_sub($rhs),
                    Star => $lhs.checked_mul($rhs),
                    Slash => $lhs.checked_div($rhs),
                    Percent => $lhs.checked_rem($rhs),
                    _ => unreachable!(),
                }
                .map(Value::$variant)
                .ok_or("integer arithmetic overflow"),
            }
        };
    }

    match (op, lhs, rhs) {
        (EqualEqual, lhs, rhs) => Ok(Value::Bool(lhs == rhs)),
        (BangEqual, lhs, rhs) => Ok(Value::Bool(lhs != rhs)),
        (_, Value::I32(lhs), Value::I32(rhs)) => integer!(lhs, rhs, I32),
        (_, Value::I64(lhs), Value::I64(rhs)) => integer!(lhs, rhs, I64),
        _ => unreachable!(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{semantic::check, source::Sources};
    use std::path::Path;

    #[test]
    fn parallel_lowering_preserves_function_indices_and_bytecode() {
        let mut sources = Sources::default();
        let mut input = String::new();
        for index in 0..96 {
            use std::fmt::Write as _;
            writeln!(
                input,
                "function f{index}(x: i32): i32 {{ return x + {index}; }}"
            )
            .unwrap();
        }
        input.push_str("function main(): i32 { return f0(0) + f42(0); }");
        let source = sources.add(Path::new("parallel.dm"), input).unwrap();
        let checked = check(source).unwrap();
        let serial = lower_with_workers(&checked, 1);
        let parallel = lower_with_workers(&checked, 4);
        assert_eq!(
            crate::bytecode::encode(&serial).unwrap(),
            crate::bytecode::encode(&parallel).unwrap()
        );
        assert_eq!(crate::vm::run(&parallel).unwrap(), 42);
    }

    #[test]
    fn lowers_fibonacci_to_typed_calls_and_branches() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("fibonacci.dm"),
                include_str!("../../../examples/fibonacci.dm").into(),
            )
            .unwrap();
        let program = lower(&check(source).unwrap());
        let dump = program.dump();
        assert!(dump.contains("function 0 fibonacci([I64]): I64"));
        assert!(dump.contains("Branch"));
        assert!(dump.contains("Call(Some("));
        assert!(dump.contains("Cast"));
    }
}
