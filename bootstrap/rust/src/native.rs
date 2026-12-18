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
use cranelift_module::{DataDescription, DataId, FuncId, Linkage, Module, default_libcall_names};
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
        .any(|f| f.registers.iter().any(|ty| ty.readable_buffer()))
    {
        return Err("std/bytes currently requires bytecode execution".into());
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
            function.params != 0 || function.results != [Type::I32]
        })
    {
        return Err("entry function must have signature main(): i32".into());
    }
    let mut flags = settings::builder();
    flags
        .set("enable_multi_ret_implicit_sret", "true")
        .map_err(|error| error.to_string())?;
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

    let filesystem = if program
        .functions
        .iter()
        .any(|f| f.registers.contains(&Type::File))
    {
        for function in &program.functions {
            if function.abi == Abi::CExport
                && ["fopen", "fgetc", "fputc", "ferror", "fclose"].contains(&function.name.as_str())
            {
                return Err(format!(
                    "C export '{}' conflicts with std/fs",
                    function.name
                ));
            }
        }
        Some(FileRuntime::declare(&mut module)?)
    } else {
        None
    };

    let mut ids = Vec::new();
    for (index, function) in program.functions.iter().enumerate() {
        let mut signature = module.make_signature();
        signature.params.extend(
            function.registers[..function.params]
                .iter()
                .map(|&ty| AbiParam::new(cl_type(ty))),
        );
        signature.returns.extend(
            function
                .results
                .iter()
                .map(|&ty| AbiParam::new(cl_type(ty))),
        );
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
        let mut paths = HashMap::new();
        for (pc, instruction) in function.code.iter().enumerate() {
            if let Op::OpenFile { path, .. } = &instruction.op {
                paths.insert(pc, c_string(&mut module, path)?);
            }
        }
        let builder = FunctionBuilder::new(&mut context.func, &mut frontend);
        let lower = Lower {
            function,
            module: &mut module,
            builder,
            ids: &ids,
            filesystem: filesystem.as_ref(),
            paths,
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
        Type::I64 | Type::File => types::I64,
        _ => unreachable!(),
    }
}

const IO_TRAP: TrapCode = TrapCode::unwrap_user(1);

struct FileRuntime {
    open: FuncId,
    read: FuncId,
    write: FuncId,
    error: FuncId,
    close: FuncId,
    read_mode: DataId,
    write_mode: DataId,
}

impl FileRuntime {
    fn declare(module: &mut ObjectModule) -> Result<Self, String> {
        let mut symbol = |name, params: &[cranelift_codegen::ir::Type], result| {
            let mut signature = module.make_signature();
            signature
                .params
                .extend(params.iter().copied().map(AbiParam::new));
            signature.returns.push(AbiParam::new(result));
            module
                .declare_function(name, Linkage::Import, &signature)
                .map_err(|error| error.to_string())
        };
        let open = symbol("fopen", &[types::I64, types::I64], types::I64)?;
        let read = symbol("fgetc", &[types::I64], types::I32)?;
        let write = symbol("fputc", &[types::I32, types::I64], types::I32)?;
        let error = symbol("ferror", &[types::I64], types::I32)?;
        let close = symbol("fclose", &[types::I64], types::I32)?;
        let read_mode = c_string(module, "rb")?;
        let write_mode = c_string(module, "wbx")?;
        Ok(Self {
            open,
            read,
            write,
            error,
            close,
            read_mode,
            write_mode,
        })
    }
}

fn c_string(module: &mut ObjectModule, text: &str) -> Result<DataId, String> {
    let id = module
        .declare_anonymous_data(false, false)
        .map_err(|error| error.to_string())?;
    let mut data = DataDescription::new();
    let mut bytes = text.as_bytes().to_vec();
    bytes.push(0);
    data.define(bytes.into());
    module
        .define_data(id, &data)
        .map_err(|error| error.to_string())?;
    Ok(id)
}

struct Lower<'a, 'b> {
    function: &'a Function,
    module: &'a mut ObjectModule,
    builder: FunctionBuilder<'b>,
    ids: &'a [FuncId],
    filesystem: Option<&'a FileRuntime>,
    paths: HashMap<usize, DataId>,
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
            Op::Argument(..)
            | Op::RuntimePath { .. }
            | Op::NewBuffer(_)
            | Op::PushByte(..)
            | Op::BufferByte(..)
            | Op::BufferLen(..) => {
                unreachable!("checked backend support")
            }
            Op::OpenFile { dest, write, .. } => {
                let fs = self.filesystem.unwrap();
                let path = self.data_address(self.paths[&pc]);
                let mode = self.data_address(if write { fs.write_mode } else { fs.read_mode });
                let file = self.runtime_call(fs.open, &[path, mode]);
                self.builder.ins().trapz(file, IO_TRAP);
                (dest, file)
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
            Op::DropOwner(file) => {
                let close = self.filesystem.unwrap().close;
                let file = self.builder.use_var(var(file));
                let result = self.runtime_call(close, &[file]);
                self.builder.ins().trapnz(result, IO_TRAP);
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

    fn runtime_call(&mut self, function: FuncId, args: &[Value]) -> Value {
        let function = self
            .module
            .declare_func_in_func(function, self.builder.func);
        let call = self.builder.ins().call(function, args);
        self.builder.inst_results(call)[0]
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
