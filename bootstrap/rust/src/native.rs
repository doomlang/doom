//! Host object emission and linking from the verified register IR.

use std::{
    collections::HashMap,
    io::Write,
    path::{Path, PathBuf},
    process::Command,
};

use cranelift_codegen::{
    ir::{
        AbiParam, Block, InstBuilder, MemFlags, StackSlot, StackSlotData, StackSlotKind, TrapCode,
        UserFuncName, Value, condcodes::IntCC, types,
    },
    settings::{self, Configurable},
};
use cranelift_frontend::{FunctionBuilder, FunctionBuilderContext, Variable};
use cranelift_module::{FuncId, Linkage, Module, default_libcall_names};
use cranelift_object::{ObjectBuilder, ObjectModule};

use crate::{
    ir::{Function, Op, Program, Value as Constant},
    lexer::Kind::{self, *},
    semantic::Type,
    syntax::Abi,
    verify::verify,
};

pub fn build(
    program: &Program,
    output: &Path,
    object: bool,
    optimized: bool,
    libraries: &[PathBuf],
) -> Result<(), String> {
    let bytes = object_bytes(program, !object, optimized)?;
    let parent = output
        .parent()
        .filter(|path| !path.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    if object {
        let mut file =
            tempfile::NamedTempFile::new_in(parent).map_err(|error| error.to_string())?;
        file.write_all(&bytes).map_err(|error| error.to_string())?;
        file.persist_noclobber(output)
            .map_err(|error| error.to_string())?;
    } else {
        let directory =
            tempfile::tempdir_in(parent.canonicalize().map_err(|error| error.to_string())?)
                .map_err(|error| error.to_string())?;
        let source = directory.path().join("doom.o");
        let binary = directory.path().join("doom-program");
        std::fs::write(&source, bytes).map_err(|error| error.to_string())?;
        let cc = std::env::var_os("CC").unwrap_or_else(|| "cc".into());
        let mut command = Command::new(&cc);
        command.arg(source);
        for library in libraries {
            command.arg(
                library
                    .canonicalize()
                    .map_err(|error| format!("{}: {error}", library.display()))?,
            );
        }
        let result = command
            .arg("-o")
            .arg(&binary)
            .output()
            .map_err(|error| format!("could not invoke {cc:?}: {error}"))?;
        if !result.status.success() {
            return Err(format!(
                "host linker failed ({})\n{}",
                result.status,
                String::from_utf8_lossy(&result.stderr).trim_end()
            ));
        }
        std::fs::hard_link(binary, output).map_err(|error| error.to_string())?;
    }
    Ok(())
}

pub fn object_bytes(
    program: &Program,
    executable: bool,
    optimized: bool,
) -> Result<Vec<u8>, String> {
    verify(program)?;
    if program
        .functions
        .iter()
        .any(|f| f.registers.contains(&Type::File))
    {
        return Err("std/fs requires bytecode execution in this bootstrap".into());
    }
    if !cfg!(any(
        all(target_os = "macos", target_arch = "aarch64"),
        all(target_os = "linux", target_arch = "x86_64"),
    )) {
        return Err(
            "native compilation currently supports macOS ARM64 and Linux x86-64 hosts".into(),
        );
    }
    if executable
        && program.entry.is_none_or(|entry| {
            let function = &program.functions[entry as usize];
            function.params != 0 || function.result != Type::I32
        })
    {
        return Err("entry function must have signature main(): i32".into());
    }
    let mut flags = settings::builder();
    flags
        .set("is_pic", "true")
        .map_err(|error| error.to_string())?;
    flags
        .set("opt_level", if optimized { "speed" } else { "none" })
        .map_err(|error| error.to_string())?;
    let isa = cranelift_native::builder_with_options(false)
        .map_err(str::to_owned)?
        .finish(settings::Flags::new(flags))
        .map_err(|error| error.to_string())?;
    let mut module = ObjectModule::new(
        ObjectBuilder::new(isa, "doom", default_libcall_names())
            .map_err(|error| error.to_string())?,
    );

    let mut ids = Vec::new();
    for (index, function) in program.functions.iter().enumerate() {
        let mut signature = module.make_signature();
        signature.params.extend(
            function.registers[..function.params]
                .iter()
                .map(|&ty| AbiParam::new(cl_type(ty))),
        );
        if function.result != Type::Void {
            signature
                .returns
                .push(AbiParam::new(cl_type(function.result)));
        }
        let id = match function.abi {
            Abi::CImport => module.declare_function(&function.name, Linkage::Import, &signature),
            Abi::CExport => module.declare_function(&function.name, Linkage::Export, &signature),
            Abi::Doom if executable && program.entry == Some(index as u32) => {
                module.declare_function("main", Linkage::Export, &signature)
            }
            Abi::Doom => module.declare_anonymous_function(&signature),
        }
        .map_err(|error| error.to_string())?;
        ids.push(id);
    }
    let mut context = module.make_context();
    let mut frontend = FunctionBuilderContext::new();
    for (function, &id) in program.functions.iter().zip(&ids) {
        if function.abi == Abi::CImport {
            continue;
        }
        context.func.signature = module
            .declarations()
            .get_function_decl(id)
            .signature
            .clone();
        context.func.name = UserFuncName::user(0, id.as_u32());
        let builder = FunctionBuilder::new(&mut context.func, &mut frontend);
        let lower = Lower {
            function,
            module: &mut module,
            builder,
            ids: &ids,
            vars: Vec::new(),
            blocks: vec![None; function.code.len()],
            arrays: HashMap::new(),
            homes: vec![None; function.registers.len()],
        };
        lower.translate();
        module
            .define_function(id, &mut context)
            .map_err(|error| format!("{}: {error:?}", function.name))?;
        module.clear_context(&mut context);
    }
    module.finish().emit().map_err(|error| error.to_string())
}

fn cl_type(ty: Type) -> cranelift_codegen::ir::Type {
    match ty {
        Type::Bool => types::I8,
        Type::I32 => types::I32,
        Type::I64 => types::I64,
        _ => unreachable!(),
    }
}

struct Lower<'a, 'b> {
    function: &'a Function,
    module: &'a mut ObjectModule,
    builder: FunctionBuilder<'b>,
    ids: &'a [FuncId],
    vars: Vec<Variable>,
    blocks: Vec<Option<Block>>,
    arrays: HashMap<crate::ir::Register, StackSlot>,
    homes: Vec<Option<(StackSlot, i32)>>,
}

impl Lower<'_, '_> {
    fn mark(&mut self, pc: usize) {
        if self.blocks[pc].is_none() {
            self.blocks[pc] = Some(self.builder.create_block());
        }
    }

    fn translate(mut self) {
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
            Op::OpenFile { .. }
            | Op::MoveFile(..)
            | Op::ReadFile(..)
            | Op::WriteFile(..)
            | Op::CloseFile(..) => unreachable!("filesystem bytecode only"),
            Op::Call(dest, index, ref args) => {
                let function = self
                    .module
                    .declare_func_in_func(self.ids[index as usize], self.builder.func);
                let args: Vec<_> = args
                    .iter()
                    .map(|&arg| self.builder.use_var(var(arg)))
                    .collect();
                let call = self.builder.ins().call(function, &args);
                let Some(dest) = dest else {
                    return false;
                };
                (dest, self.builder.inst_results(call)[0])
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
                if let Some(reg) = value {
                    let value = self.builder.use_var(var(reg));
                    self.builder.ins().return_(&[value]);
                } else {
                    self.builder.ins().return_(&[]);
                }
                return true;
            }
        };
        self.builder.def_var(self.vars[dest as usize], value);
        if let Some((slot, offset)) = self.homes[dest as usize] {
            self.builder.ins().stack_store(value, slot, offset);
        }
        false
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
