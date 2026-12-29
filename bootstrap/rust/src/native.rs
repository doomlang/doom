//! Host object emission and linking from the verified register IR.

mod lower;
mod runtime;

use lower::Lower;
use runtime::{BufferRuntime, FileRuntime, c_string, define_buffer_entry};

use std::{
    collections::HashMap,
    io::Write,
    path::{Path, PathBuf},
    process::Command,
};

use cranelift_codegen::{
    ir::{AbiParam, UserFuncName, types},
    settings::{self, Configurable},
};
use cranelift_frontend::{FunctionBuilder, FunctionBuilderContext};
use cranelift_module::{Linkage, Module, default_libcall_names};
use cranelift_object::{ObjectBuilder, ObjectModule};

use crate::{
    ir::{Op, Program},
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

pub(crate) fn stage_runtime(directory: &Path) -> std::io::Result<PathBuf> {
    let source = directory.join("doom-bytes.c");
    std::fs::write(&source, include_str!("../../../runtime/bytes.c"))?;
    std::fs::write(
        directory.join("doom_runtime.h"),
        include_str!("../../../runtime/doom_runtime.h"),
    )?;
    Ok(source)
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
            let runtime = stage_runtime(directory.path()).map_err(|error| error.to_string())?;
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
        all(
            target_os = "linux",
            any(target_arch = "x86_64", target_arch = "aarch64")
        ),
    )) {
        return Err(
            "native compilation currently supports macOS ARM64, Linux x86-64, and Linux ARM64 hosts".into(),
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
            if let Op::OpenFile { path, .. }
            | Op::PrintLine(path)
            | Op::AppendLiteral { text: path, .. } = &instruction.op
            {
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
