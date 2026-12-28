use std::collections::HashMap;

use cranelift_codegen::ir::{
    Block, InstBuilder, MemFlags, StackSlot, StackSlotData, StackSlotKind, TrapCode, Value,
    condcodes::IntCC, types,
};
use cranelift_frontend::{FunctionBuilder, Variable};
use cranelift_module::{DataId, FuncId, Module};
use cranelift_object::ObjectModule;

use crate::{
    ir::{Function, Op, Value as Constant},
    lexer::Kind::{self, *},
    semantic::Type,
};

use super::{
    cl_type,
    runtime::{BufferRuntime, FileRuntime},
};

const IO_TRAP: TrapCode = TrapCode::unwrap_user(1);

pub(super) struct Lower<'a, 'b> {
    pub(super) function: &'a Function,
    pub(super) module: &'a mut ObjectModule,
    pub(super) builder: FunctionBuilder<'b>,
    pub(super) ids: &'a [FuncId],
    pub(super) filesystem: Option<&'a FileRuntime>,
    pub(super) buffers: Option<&'a BufferRuntime>,
    pub(super) paths: HashMap<usize, DataId>,
    pub(super) vars: Vec<Variable>,
    pub(super) blocks: Vec<Option<Block>>,
    pub(super) arrays: HashMap<crate::ir::Register, StackSlot>,
    pub(super) homes: Vec<Option<(StackSlot, i32)>>,
}

impl Lower<'_, '_> {
    fn mark(&mut self, pc: usize) {
        if self.blocks[pc].is_none() {
            self.blocks[pc] = Some(self.builder.create_block());
        }
    }

    pub(super) fn translate(mut self) {
        self.mark(0);
        for (pc, instruction) in self.function.code.iter().enumerate() {
            match instruction.op {
                Op::Branch { target, .. } => {
                    self.mark(target as usize);
                    self.mark(pc + 1);
                }
                Op::Jump(target) => self.mark(target as usize),
                Op::Index { base, length, .. } => {
                    self.arrays.entry(base).or_insert_with(|| {
                        let slot = self.builder.create_sized_stack_slot(StackSlotData::new(
                            StackSlotKind::ExplicitSlot,
                            length * 4,
                            2,
                        ));
                        for offset in 0..length {
                            self.homes[(base + offset) as usize] =
                                Some((slot, (offset * 4) as i32));
                        }
                        slot
                    });
                }
                _ => {}
            }
        }
        for &ty in &self.function.registers {
            self.vars.push(self.builder.declare_var(cl_type(ty)));
        }
        let entry = self.builder.create_block();
        self.builder.append_block_params_for_function_params(entry);
        self.builder.switch_to_block(entry);
        for index in 0..self.function.params {
            let value = self.builder.block_params(entry)[index];
            self.builder.def_var(self.vars[index], value);
        }
        self.builder.ins().jump(self.blocks[0].unwrap(), &[]);
        let mut terminated = true;
        for (pc, instruction) in self.function.code.iter().enumerate() {
            if let Some(block) = self.blocks[pc] {
                if !terminated {
                    self.builder.ins().jump(block, &[]);
                }
                self.builder.switch_to_block(block);
            }
            terminated = self.instruction(pc, &instruction.op);
        }
        self.builder.seal_all_blocks();
        self.builder.finalize();
    }

    fn instruction(&mut self, pc: usize, op: &Op) -> bool {
        let var = |index: u32| self.vars[index as usize];
        let (dest, value) = match *op {
            Op::Load(dest, value) => {
                let immediate = match value {
                    Constant::Bool(value) => i64::from(value),
                    Constant::I32(value) => i64::from(value),
                    Constant::I64(value) => value,
                };
                (
                    dest,
                    self.builder.ins().iconst(cl_type(value.ty()), immediate),
                )
            }
            Op::Copy(dest, src) => (dest, self.builder.use_var(var(src))),
            Op::Unary(dest, op, src) => {
                let value = self.builder.use_var(var(src));
                let value = match op {
                    Bang => self.builder.ins().icmp_imm(IntCC::Equal, value, 0),
                    Minus => {
                        let zero = self
                            .builder
                            .ins()
                            .iconst(cl_type(self.function.registers[dest as usize]), 0);
                        self.checked_arithmetic(Minus, zero, value)
                    }
                    _ => unreachable!(),
                };
                (dest, value)
            }
            Op::Binary(dest, op, lhs, rhs) => {
                let a = self.builder.use_var(var(lhs));
                let b = self.builder.use_var(var(rhs));
                (
                    dest,
                    self.binary(op, a, b, self.function.registers[lhs as usize]),
                )
            }
            Op::Cast(dest, src) => {
                let value = self.builder.use_var(var(src));
                let value = match (
                    self.function.registers[dest as usize],
                    self.function.registers[src as usize],
                ) {
                    (Type::I64, Type::I32) => self.builder.ins().sextend(types::I64, value),
                    (Type::I32, Type::I64) => {
                        let reduced = self.builder.ins().ireduce(types::I32, value);
                        let restored = self.builder.ins().sextend(types::I64, reduced);
                        let overflow = self.builder.ins().icmp(IntCC::NotEqual, value, restored);
                        self.builder
                            .ins()
                            .trapnz(overflow, TrapCode::INTEGER_OVERFLOW);
                        reduced
                    }
                    _ => value,
                };
                (dest, value)
            }
            Op::SimdBinary(dest, op, lhs, rhs) => {
                use crate::ir::SimdOp;
                let [lhs, rhs] = [lhs, rhs].map(|base| {
                    let first = self.builder.use_var(var(base));
                    let mut vector = self.builder.ins().splat(types::I32X4, first);
                    for lane in 1..4u8 {
                        let value = self.builder.use_var(var(base + u32::from(lane)));
                        vector = self.builder.ins().insertlane(vector, value, lane);
                    }
                    vector
                });
                let result = match op {
                    SimdOp::Add => self.builder.ins().iadd(lhs, rhs),
                    SimdOp::And => self.builder.ins().band(lhs, rhs),
                    SimdOp::Or => self.builder.ins().bor(lhs, rhs),
                    SimdOp::Xor => self.builder.ins().bxor(lhs, rhs),
                };
                for lane in 0..4u8 {
                    let value = self.builder.ins().extractlane(result, lane);
                    self.assign(dest + u32::from(lane), value);
                }
                return false;
            }
            Op::Index {
                dest,
                base,
                length,
                index,
            } => {
                let index = self.builder.use_var(var(index));
                let out = self.builder.ins().icmp_imm(
                    IntCC::UnsignedGreaterThanOrEqual,
                    index,
                    i64::from(length),
                );
                self.builder.ins().trapnz(out, TrapCode::HEAP_OUT_OF_BOUNDS);
                let offset = self.builder.ins().uextend(types::I64, index);
                let offset = self.builder.ins().ishl_imm(offset, 2);
                let base = self
                    .builder
                    .ins()
                    .stack_addr(types::I64, self.arrays[&base], 0);
                let address = self.builder.ins().iadd(base, offset);
                let value = self
                    .builder
                    .ins()
                    .load(types::I32, MemFlags::new(), address, 0);
                (dest, value)
            }
            Op::NewBuffer(dest) => {
                let buffer = self.runtime_call(self.buffers.unwrap().new, &[]);
                self.builder.ins().trapz(buffer, IO_TRAP);
                (dest, buffer)
            }
            Op::Sha256Parts {
                dest,
                input,
                output,
            } => {
                let input = self.builder.use_var(var(input));
                let output = self.builder.use_var(var(output));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().sha256_parts, &[input, output]),
                )
            }
            Op::Sha256Bytes {
                dest,
                input,
                output,
            } => {
                let input = self.builder.use_var(var(input));
                let output = self.builder.use_var(var(output));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().sha256, &[input, output]),
                )
            }
            Op::TryCreateDirectory(dest, path) => {
                let path = self.builder.use_var(var(path));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().try_create_dir, &[path]),
                )
            }
            Op::TryListDir { dest, path, output } => {
                let path = self.builder.use_var(var(path));
                let output = self.builder.use_var(var(output));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().try_list_dir, &[path, output]),
                )
            }
            Op::TryCanonicalPath { dest, path, output } => {
                let path = self.builder.use_var(var(path));
                let output = self.builder.use_var(var(output));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().try_canonical_path, &[path, output]),
                )
            }
            Op::TryReadFile {
                dest,
                path,
                limit,
                output,
            } => {
                let path = self.builder.use_var(var(path));
                let limit = self.builder.use_var(var(limit));
                let output = self.builder.use_var(var(output));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().try_read_file, &[path, limit, output]),
                )
            }
            Op::TryWriteFile { dest, path, input } => {
                let path = self.builder.use_var(var(path));
                let input = self.builder.use_var(var(input));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().try_write_file, &[path, input]),
                )
            }
            Op::TryReplaceFile { dest, path, input } => {
                let path = self.builder.use_var(var(path));
                let input = self.builder.use_var(var(input));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().try_replace_file, &[path, input]),
                )
            }
            Op::CanonicalPath(dest, source) => {
                let source = self.builder.use_var(var(source));
                let buffer = self.runtime_call(self.buffers.unwrap().canonical, &[source]);
                self.builder.ins().trapz(buffer, IO_TRAP);
                (dest, buffer)
            }
            Op::ArgumentCount(dest) => (
                dest,
                self.runtime_call(self.buffers.unwrap().arg_count, &[]),
            ),
            Op::AppendLiteral { dest, output, .. } => {
                let output = self.builder.use_var(var(output));
                let text = self.data_address(self.paths[&pc]);
                let result =
                    self.runtime_call(self.buffers.unwrap().append_literal, &[output, text]);
                (
                    dest,
                    self.builder.ins().icmp_imm(IntCC::NotEqual, result, 0),
                )
            }
            Op::PrintBytes(buffer) => {
                let buffer = self.builder.use_var(var(buffer));
                let status = self.runtime_call(self.buffers.unwrap().print_bytes, &[buffer]);
                self.builder.ins().trapnz(status, IO_TRAP);
                return false;
            }
            Op::PrintLine(_) => {
                let text = self.data_address(self.paths[&pc]);
                let status = self.runtime_call(self.buffers.unwrap().print_line, &[text]);
                self.builder.ins().trapnz(status, IO_TRAP);
                return false;
            }
            Op::Argument(dest, index) => {
                let index = self.builder.use_var(var(index));
                let buffer = self.runtime_call(self.buffers.unwrap().argument, &[index]);
                self.builder.ins().trapz(buffer, IO_TRAP);
                (dest, buffer)
            }
            Op::SetWord(buffer, offset, src) => {
                let buffer = self.builder.use_var(var(buffer));
                let offset = self.builder.use_var(var(offset));
                let value = self.builder.use_var(var(src));
                let status =
                    self.runtime_call(self.buffers.unwrap().set_word, &[buffer, offset, value]);
                self.builder.ins().trapnz(status, IO_TRAP);
                return false;
            }
            Op::Truncate(buffer, length) => {
                let buffer = self.builder.use_var(var(buffer));
                let length = self.builder.use_var(var(length));
                let status = self.runtime_call(self.buffers.unwrap().truncate, &[buffer, length]);
                self.builder.ins().trapnz(status, IO_TRAP);
                return false;
            }
            Op::PushByte(buffer, src) | Op::PushWord(buffer, src) => {
                let buffer = self.builder.use_var(var(buffer));
                let byte = self.builder.use_var(var(src));
                let fs = self.buffers.unwrap();
                let push = if matches!(op, Op::PushWord(..)) {
                    fs.word
                } else {
                    fs.push
                };
                let status = self.runtime_call(push, &[buffer, byte]);
                self.builder.ins().trapnz(status, IO_TRAP);
                return false;
            }
            Op::BufferByte(dest, buffer, index) | Op::ByteOrEof(dest, buffer, index) => {
                let buffer = self.builder.use_var(var(buffer));
                let index = self.builder.use_var(var(index));
                let byte = self.runtime_call(self.buffers.unwrap().at, &[buffer, index]);
                let checked = if matches!(op, Op::ByteOrEof(..)) {
                    index
                } else {
                    byte
                };
                let invalid = self
                    .builder
                    .ins()
                    .icmp_imm(IntCC::SignedLessThan, checked, 0);
                self.builder.ins().trapnz(invalid, IO_TRAP);
                (dest, byte)
            }
            Op::BufferLen(dest, buffer) => {
                let buffer = self.builder.use_var(var(buffer));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().len, &[buffer]),
                )
            }
            Op::OpenStream { dest, path, write } => {
                let path = self.builder.use_var(var(path));
                let mode = self.builder.ins().iconst(types::I32, i64::from(write));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().stream_open, &[path, mode]),
                )
            }
            Op::StreamStatus(dest, stream) => {
                let stream = self.builder.use_var(var(stream));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().stream_status, &[stream]),
                )
            }
            Op::ReadChunk {
                dest,
                stream,
                limit,
                output,
            } => {
                let args = [stream, limit, output].map(|reg| self.builder.use_var(var(reg)));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().stream_read, &args),
                )
            }
            Op::WriteChunk {
                dest,
                stream,
                input,
                start,
                end,
            } => {
                let args = [stream, input, start, end].map(|reg| self.builder.use_var(var(reg)));
                (
                    dest,
                    self.runtime_call(self.buffers.unwrap().stream_write, &args),
                )
            }
            Op::RuntimePath {
                dest,
                buffer,
                write,
            } => {
                let buffer = self.builder.use_var(var(buffer));
                let path = self.runtime_call(self.buffers.unwrap().path, &[buffer]);
                self.builder.ins().trapz(path, IO_TRAP);
                (dest, self.open_file(path, write))
            }
            Op::OpenFile { dest, write, .. } => {
                let path = self.data_address(self.paths[&pc]);
                (dest, self.open_file(path, write))
            }
            Op::MoveOwner(dest, source) => (dest, self.builder.use_var(var(source))),
            Op::ReadFile(dest, source) => {
                let fs = self.filesystem.unwrap();
                let source = self.builder.use_var(var(source));
                let byte = self.runtime_call(fs.read, &[source]);
                let error = self.runtime_call(fs.error, &[source]);
                self.builder.ins().trapnz(error, IO_TRAP);
                (dest, byte)
            }
            Op::WriteFile(file, source) => {
                let fs = self.filesystem.unwrap();
                let file = self.builder.use_var(var(file));
                let source = self.builder.use_var(var(source));
                let out = self
                    .builder
                    .ins()
                    .icmp_imm(IntCC::UnsignedGreaterThan, source, 255);
                self.builder.ins().trapnz(out, IO_TRAP);
                let result = self.runtime_call(fs.write, &[source, file]);
                let error = self
                    .builder
                    .ins()
                    .icmp_imm(IntCC::SignedLessThan, result, 0);
                self.builder.ins().trapnz(error, IO_TRAP);
                return false;
            }
            Op::DropOwner(owner) => {
                let value = self.builder.use_var(var(owner));
                match self.function.registers[owner as usize] {
                    Type::Buffer => {
                        self.emit_call(self.buffers.unwrap().drop, &[value]);
                    }
                    Type::FileStream => {
                        self.emit_call(self.buffers.unwrap().stream_drop, &[value]);
                    }
                    _ => {
                        let result = self.runtime_call(self.filesystem.unwrap().close, &[value]);
                        self.builder.ins().trapnz(result, IO_TRAP);
                    }
                }
                return false;
            }
            Op::Call(dest, index, ref args) => {
                let function = self
                    .module
                    .declare_func_in_func(self.ids[index as usize], self.builder.func);
                let args: Vec<_> = args
                    .iter()
                    .map(|&arg| self.builder.use_var(var(arg)))
                    .collect();
                let call = self.builder.ins().call(function, &args);
                if let Some(dest) = dest {
                    let results = self.builder.inst_results(call).to_vec();
                    for (offset, value) in results.into_iter().enumerate() {
                        self.assign(dest + offset as u32, value);
                    }
                }
                return false;
            }
            Op::Branch { test, when, target } => {
                let test = self.builder.use_var(var(test));
                let target = self.blocks[target as usize].unwrap();
                let next = self.blocks[pc + 1].unwrap();
                let (yes, no) = if when { (target, next) } else { (next, target) };
                self.builder.ins().brif(test, yes, &[], no, &[]);
                return true;
            }
            Op::Jump(target) => {
                self.builder
                    .ins()
                    .jump(self.blocks[target as usize].unwrap(), &[]);
                return true;
            }
            Op::Return(value) => {
                let values = value.map_or_else(Vec::new, |base| {
                    (base..base + self.function.results.len() as u32)
                        .map(|reg| self.builder.use_var(var(reg)))
                        .collect()
                });
                self.builder.ins().return_(&values);
                return true;
            }
        };
        self.assign(dest, value);
        false
    }

    fn assign(&mut self, dest: crate::ir::Register, value: Value) {
        self.builder.def_var(self.vars[dest as usize], value);
        if let Some((slot, offset)) = self.homes[dest as usize] {
            self.builder.ins().stack_store(value, slot, offset);
        }
    }

    fn data_address(&mut self, data: DataId) -> Value {
        let address = self.module.declare_data_in_func(data, self.builder.func);
        self.builder.ins().global_value(types::I64, address)
    }

    fn emit_call(&mut self, function: FuncId, args: &[Value]) -> cranelift_codegen::ir::Inst {
        let function = self
            .module
            .declare_func_in_func(function, self.builder.func);
        self.builder.ins().call(function, args)
    }

    fn runtime_call(&mut self, function: FuncId, args: &[Value]) -> Value {
        let call = self.emit_call(function, args);
        self.builder.inst_results(call)[0]
    }

    fn open_file(&mut self, path: Value, write: bool) -> Value {
        let fs = self.filesystem.unwrap();
        let mode = self.data_address(if write { fs.write_mode } else { fs.read_mode });
        let file = self.runtime_call(fs.open, &[path, mode]);
        self.builder.ins().trapz(file, IO_TRAP);
        file
    }

    fn checked_arithmetic(&mut self, op: Kind, a: Value, b: Value) -> Value {
        let (result, overflow) = match op {
            Plus => self.builder.ins().sadd_overflow(a, b),
            Minus => self.builder.ins().ssub_overflow(a, b),
            Star => self.builder.ins().smul_overflow(a, b),
            _ => unreachable!(),
        };
        self.builder
            .ins()
            .trapnz(overflow, TrapCode::INTEGER_OVERFLOW);
        result
    }

    fn binary(&mut self, op: Kind, a: Value, b: Value, ty: Type) -> Value {
        let condition = match op {
            Plus | Minus | Star => return self.checked_arithmetic(op, a, b),
            Slash => return self.builder.ins().sdiv(a, b),
            Percent => {
                let min = if ty == Type::I32 {
                    i64::from(i32::MIN)
                } else {
                    i64::MIN
                };
                let min_lhs = self.builder.ins().icmp_imm(IntCC::Equal, a, min);
                let neg_one_rhs = self.builder.ins().icmp_imm(IntCC::Equal, b, -1);
                let overflow = self.builder.ins().band(min_lhs, neg_one_rhs);
                self.builder
                    .ins()
                    .trapnz(overflow, TrapCode::INTEGER_OVERFLOW);
                return self.builder.ins().srem(a, b);
            }
            EqualEqual => IntCC::Equal,
            BangEqual => IntCC::NotEqual,
            Less => IntCC::SignedLessThan,
            LessEqual => IntCC::SignedLessThanOrEqual,
            Greater => IntCC::SignedGreaterThan,
            GreaterEqual => IntCC::SignedGreaterThanOrEqual,
            _ => unreachable!(),
        };
        self.builder.ins().icmp(condition, a, b)
    }
}
