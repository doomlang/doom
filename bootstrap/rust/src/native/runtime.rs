use cranelift_codegen::ir::{AbiParam, InstBuilder, UserFuncName, types};
use cranelift_frontend::{FunctionBuilder, FunctionBuilderContext};
use cranelift_module::{DataDescription, DataId, FuncId, Linkage, Module};
use cranelift_object::ObjectModule;

pub(super) struct BufferRuntime {
    pub(super) set_args: FuncId,
    pub(super) argument: FuncId,
    pub(super) arg_count: FuncId,
    pub(super) print_line: FuncId,
    pub(super) print_bytes: FuncId,
    pub(super) append_literal: FuncId,
    pub(super) new: FuncId,
    pub(super) drop: FuncId,
    pub(super) push: FuncId,
    pub(super) word: FuncId,
    pub(super) set_word: FuncId,
    pub(super) truncate: FuncId,
    pub(super) at: FuncId,
    pub(super) len: FuncId,
    pub(super) path: FuncId,
    pub(super) canonical: FuncId,
    pub(super) sha256_parts: FuncId,
    pub(super) sha256: FuncId,
    pub(super) stream_open: FuncId,
    pub(super) stream_status: FuncId,
    pub(super) stream_read: FuncId,
    pub(super) stream_write: FuncId,
    pub(super) stream_drop: FuncId,
    pub(super) try_create_dir: FuncId,
    pub(super) try_list_dir: FuncId,
    pub(super) try_canonical_path: FuncId,
    pub(super) try_read_file: FuncId,
    pub(super) try_replace_file: FuncId,
    pub(super) try_write_file: FuncId,
}

impl BufferRuntime {
    pub(super) fn declare(module: &mut ObjectModule) -> Result<Self, String> {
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
            append_literal: symbol("doom_m5_append_literal", &[ptr, ptr], Some(int))?,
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

pub(super) fn define_buffer_entry(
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

pub(super) struct FileRuntime {
    pub(super) open: FuncId,
    pub(super) read: FuncId,
    pub(super) write: FuncId,
    pub(super) error: FuncId,
    pub(super) close: FuncId,
    pub(super) read_mode: DataId,
    pub(super) write_mode: DataId,
}

impl FileRuntime {
    pub(super) fn declare(module: &mut ObjectModule) -> Result<Self, String> {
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

pub(super) fn c_string(module: &mut ObjectModule, text: &str) -> Result<DataId, String> {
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
