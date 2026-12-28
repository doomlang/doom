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

pub(crate) fn needs_runtime(program: &Program) -> bool {
    program.functions.iter().any(|f| {
        f.registers
            .iter()
            .any(|ty| ty.readable_buffer() || *ty == Type::FileStream)
            || f.code.iter().any(|instruction| {
                matches!(instruction.op, Op::ArgumentCount(_) | Op::PrintLine(_))
            })
    })
}

fn needs_checksum(program: &Program) -> bool {
    program
        .functions
        .iter()
        .flat_map(|f| &f.code)
        .any(|instruction| {
            matches!(
                instruction.op,
                Op::Sha256Bytes { .. } | Op::Sha256Parts { .. }
            )
        })
}

pub(crate) fn configure_checksum(program: &Program, command: &mut Command) {
    if needs_checksum(program) {
        command.arg("-DDOOM_SHA256");
        if cfg!(target_os = "linux") {
            command.arg("-lcrypto");
        }
    }
}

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
        if needs_runtime(program) {
            let runtime = directory.path().join("doom-bytes.c");
            std::fs::write(&runtime, include_str!("../../../runtime/bytes.c"))
                .map_err(|error| error.to_string())?;
            command
                .arg("-std=c11")
                .arg(if optimized { "-O2" } else { "-O0" })
                .arg(runtime);
        }
        for library in libraries {
            command.arg(
                library
                    .canonicalize()
                    .map_err(|error| format!("{}: {error}", library.display()))?,
            );
        }
        configure_checksum(program, &mut command);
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

pub(crate) fn validate_host(program: &Program, executable: bool) -> Result<(), String> {
    if needs_runtime(program) && !executable {
        return Err("this program requires executable linking with the DOOM runtime".into());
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
    if program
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
    }
    if needs_runtime(program)
        && program
            .functions
            .iter()
            .any(|function| function.abi != Abi::Doom && function.name.starts_with("doom_m5_"))
    {
        return Err("C symbol conflicts with the DOOM runtime".into());
    }
    if needs_checksum(program) {
        let symbols: &[&str] = if cfg!(target_os = "macos") {
            &[
                "CC_SHA256",
                "CC_SHA256_Init",
                "CC_SHA256_Update",
                "CC_SHA256_Final",
            ]
        } else {
            &[
                "SHA256",
                "EVP_sha256",
                "EVP_MD_CTX_new",
                "EVP_MD_CTX_free",
                "EVP_DigestInit_ex",
                "EVP_DigestUpdate",
                "EVP_DigestFinal_ex",
            ]
        };
        if let Some(function) = program
            .functions
            .iter()
            .find(|f| f.abi == Abi::CExport && symbols.contains(&f.name.as_str()))
        {
            return Err(format!(
                "C export '{}' conflicts with the checksum runtime",
                function.name
            ));
        }
    }
    let prints = program.functions.iter().any(|function| {
        function
            .code
            .iter()
            .any(|instruction| matches!(instruction.op, Op::PrintLine(_) | Op::PrintBytes(_)))
    });
    if prints {
        for function in &program.functions {
            if function.abi == Abi::CExport
                && ["puts", "fwrite", "fflush", "stdout", "__stdoutp"]
                    .contains(&function.name.as_str())
            {
                return Err(format!(
                    "C export '{}' conflicts with std/io",
                    function.name
                ));
            }
        }
    }
    if needs_runtime(program)
        && let Some(function) = program.functions.iter().find(|f| {
            f.abi == Abi::CExport
                && [
                    "calloc",
                    "free",
                    "realloc",
                    "memchr",
                    "memcpy",
                    "strlen",
                    "realpath",
                    "open",
                    "read",
                    "write",
                    "close",
                    "mkdir",
                    "mkstemp",
                    "rename",
                    "unlink",
                    "strrchr",
                    "__error",
                    "__errno_location",
                    "puts",
                    "fwrite",
                    "fflush",
                    "stdout",
                    "__stdoutp",
                ]
                .contains(&f.name.as_str())
        })
    {
        return Err(format!(
            "C export '{}' conflicts with the DOOM runtime",
            function.name
        ));
    }
    Ok(())
}

pub fn object_bytes(
    program: &Program,
    executable: bool,
    optimized: bool,
) -> Result<Vec<u8>, String> {
    verify(program)?;
    validate_host(program, executable)?;
    let uses_buffers = needs_runtime(program);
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
        Some(FileRuntime::declare(&mut module)?)
    } else {
        None
    };

    let buffers = if uses_buffers {
        Some(BufferRuntime::declare(&mut module)?)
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
            Abi::Doom | Abi::CExport if uses_buffers && program.entry == Some(index as u32) => {
                module.declare_anonymous_function(&signature)
            }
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
            if let Op::OpenFile { path, .. } | Op::PrintLine(path) = &instruction.op {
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
            buffers: buffers.as_ref(),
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
    if let Some(buffers) = buffers {
        define_buffer_entry(
            &mut module,
            buffers.set_args,
            ids[program.entry.unwrap() as usize],
        )?;
    }
    module.finish().emit().map_err(|error| error.to_string())
}

fn cl_type(ty: Type) -> cranelift_codegen::ir::Type {
    match ty {
        Type::Bool => types::I8,
        Type::I32 => types::I32,
        Type::I64
        | Type::File
        | Type::FileStream
        | Type::Buffer
        | Type::BufferRef
        | Type::BufferMut => types::I64,
        _ => unreachable!(),
    }
}

const IO_TRAP: TrapCode = TrapCode::unwrap_user(1);

struct BufferRuntime {
    set_args: FuncId,
    argument: FuncId,
    arg_count: FuncId,
    print_line: FuncId,
    print_bytes: FuncId,
    new: FuncId,
    drop: FuncId,
    push: FuncId,
    word: FuncId,
    set_word: FuncId,
    truncate: FuncId,
    at: FuncId,
    len: FuncId,
    path: FuncId,
    canonical: FuncId,
    sha256_parts: FuncId,
    sha256: FuncId,
    stream_open: FuncId,
    stream_status: FuncId,
    stream_read: FuncId,
    stream_write: FuncId,
    stream_drop: FuncId,
    try_create_dir: FuncId,
    try_list_dir: FuncId,
    try_canonical_path: FuncId,
    try_read_file: FuncId,
    try_replace_file: FuncId,
    try_write_file: FuncId,
}

impl BufferRuntime {
    fn declare(module: &mut ObjectModule) -> Result<Self, String> {
        let ptr = types::I64;
        let int = types::I32;
        let mut symbol = |name,
                          params: &[cranelift_codegen::ir::Type],
                          result: Option<cranelift_codegen::ir::Type>| {
            let mut signature = module.make_signature();
            signature
                .params
                .extend(params.iter().copied().map(AbiParam::new));
            signature.returns.extend(result.map(AbiParam::new));
            module
                .declare_function(name, Linkage::Import, &signature)
                .map_err(|error| error.to_string())
        };
        Ok(Self {
            set_args: symbol("doom_m5_set_args", &[int, ptr], None)?,
            arg_count: symbol("doom_m5_arg_count", &[], Some(int))?,
            print_line: symbol("doom_m5_println", &[ptr], Some(int))?,
            print_bytes: symbol("doom_m5_print_bytes", &[ptr], Some(int))?,
            argument: symbol("doom_m5_arg", &[int], Some(ptr))?,
            new: symbol("doom_m5_new", &[], Some(ptr))?,
            drop: symbol("doom_m5_drop", &[ptr], None)?,
            push: symbol("doom_m5_push", &[ptr, int], Some(int))?,
            word: symbol("doom_m5_word", &[ptr, int], Some(int))?,
            set_word: symbol("doom_m5_set_word", &[ptr, int, int], Some(int))?,
            truncate: symbol("doom_m5_truncate", &[ptr, int], Some(int))?,
            at: symbol("doom_m5_at", &[ptr, int], Some(int))?,
            len: symbol("doom_m5_len", &[ptr], Some(int))?,
            path: symbol("doom_m5_path", &[ptr], Some(ptr))?,
            canonical: symbol("doom_m5_canonical", &[ptr], Some(ptr))?,
            sha256_parts: symbol("doom_m5_sha256_parts", &[ptr, ptr], Some(int))?,
            sha256: symbol("doom_m5_sha256", &[ptr, ptr], Some(int))?,
            stream_open: symbol("doom_m5_stream_open", &[ptr, int], Some(ptr))?,
            stream_status: symbol("doom_m5_stream_status", &[ptr], Some(int))?,
            stream_read: symbol("doom_m5_stream_read", &[ptr, int, ptr], Some(int))?,
            stream_write: symbol("doom_m5_stream_write", &[ptr, ptr, int, int], Some(int))?,
            stream_drop: symbol("doom_m5_stream_drop", &[ptr], None)?,
            try_create_dir: symbol("doom_m5_try_create_dir", &[ptr], Some(int))?,
            try_list_dir: symbol("doom_m5_try_list_dir", &[ptr, ptr], Some(int))?,
            try_canonical_path: symbol("doom_m5_try_canonical_path", &[ptr, ptr], Some(int))?,
            try_read_file: symbol("doom_m5_try_read_file", &[ptr, int, ptr], Some(int))?,
            try_replace_file: symbol("doom_m5_try_replace_file", &[ptr, ptr], Some(int))?,
            try_write_file: symbol("doom_m5_try_write_file", &[ptr, ptr], Some(int))?,
        })
    }
}

fn define_buffer_entry(
    module: &mut ObjectModule,
    set_args: FuncId,
    entry: FuncId,
) -> Result<(), String> {
    let mut ctx = module.make_context();
    ctx.func
        .signature
        .params
        .extend([AbiParam::new(types::I32), AbiParam::new(types::I64)]);
    ctx.func.signature.returns.push(AbiParam::new(types::I32));
    let main = module
        .declare_function("main", Linkage::Export, &ctx.func.signature)
        .map_err(|error| error.to_string())?;
    ctx.func.name = UserFuncName::user(0, main.as_u32());
    let set_args = module.declare_func_in_func(set_args, &mut ctx.func);
    let entry = module.declare_func_in_func(entry, &mut ctx.func);
    let mut frontend = FunctionBuilderContext::new();
    let mut builder = FunctionBuilder::new(&mut ctx.func, &mut frontend);
    let block = builder.create_block();
    builder.append_block_params_for_function_params(block);
    builder.switch_to_block(block);
    let argc = builder.block_params(block)[0];
    let argv = builder.block_params(block)[1];
    builder.ins().call(set_args, &[argc, argv]);
    let call = builder.ins().call(entry, &[]);
    let status = builder.inst_results(call)[0];
    builder.ins().return_(&[status]);
    builder.seal_all_blocks();
    builder.finalize();
    module
        .define_function(main, &mut ctx)
        .map_err(|error| format!("{error:?}"))
}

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
    buffers: Option<&'a BufferRuntime>,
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
