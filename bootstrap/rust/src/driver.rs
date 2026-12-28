use std::{
    ffi::OsString,
    fs::File,
    io::{self, Read, Write},
    path::Path,
};

use crate::{
    bytecode,
    ir::{self, Program},
    project, semantic,
    source::Sources,
    verify,
    vm::{self, RunError},
};

enum PackageAction<'a> {
    Lock,
    Check,
    Run,
    Emit(&'a Path),
}

const COMMANDS: &[(&str, &str, &str)] = &[
    (
        "pkg",
        "lock|check|run [DIRECTORY] | publish [DIRECTORY] [--compiler FILE] [--std-dir DIR] | emit [DIRECTORY] -o FILE.dvm | plan [DIRECTORY] -o FILE.dpm | build [DIRECTORY] [--compiler FILE] [--std-dir DIR] [BUILD OPTIONS]",
        "Resolve and use local packages",
    ),
    (
        "fmt",
        "FILE.dm [--check|--write]",
        "Format source indentation",
    ),
    ("lsp", "", "Start the stdio language server"),
    ("deps", "FILE.dm", "List resolved project imports"),
    (
        "check",
        "FILE.dm [--compiler-device auto|cpu|gpu]",
        "Check a source project",
    ),
    (
        "run",
        "FILE.dm|FILE.dvm [--fuel COUNT] [-- ARG...]",
        "Execute with the DOOM VM",
    ),
    (
        "build",
        "FILE.dm|FILE.dvm|FILE.dli [-o OUTPUT] [--object] [--release] [--backend cranelift|llvm] [--lto] [--compiler-device auto|cpu|gpu] [--link FILE]...",
        "Build a native executable or object",
    ),
    (
        "emit",
        "--kind bytecode|link-ir|ir|llvm-ir|tokens|c-header FILE.dm [-o FILE] [--cache-dir DIR] [--compiler-device auto|cpu|gpu]",
        "Write a compiler artifact",
    ),
];

fn help(tool: &str, command: Option<&str>) -> Result<String, String> {
    use std::fmt::Write as _;
    if let Some(command) = command {
        let (_, usage, description) = COMMANDS
            .iter()
            .find(|(name, _, _)| *name == command)
            .ok_or_else(|| format!("{tool}: unknown command {command:?}"))?;
        return Ok(format!("{description}\n\nUsage: {tool} {command} {usage}"));
    }
    let mut output =
        format!("Data-Oriented Optimizing Machine\n\nUsage: {tool} <COMMAND>\n\nCommands:\n");
    for (command, _, description) in COMMANDS {
        writeln!(output, "  {command:<8}{description}").unwrap();
    }
    write!(output, "\nRun '{tool} help <COMMAND>' for command options.\nUse --version to show the bootstrap version.").unwrap();
    Ok(output)
}

pub fn main(tool: &str) {
    match dispatch(tool, &std::env::args_os().skip(1).collect::<Vec<_>>()) {
        Ok(code) => std::process::exit(code),
        Err(message) => {
            eprintln!("{message}");
            std::process::exit(1);
        }
    }
}

fn dispatch(tool: &str, args: &[OsString]) -> Result<i32, String> {
    match args {
        [] => {
            print_output(&help(tool, None)?)?;
            Ok(0)
        }
        [flag] if flag == "--help" || flag == "-h" || flag == "help" => {
            print_output(&help(tool, None)?)?;
            Ok(0)
        }
        [flag] if flag == "--version" || flag == "-V" => {
            print_output(&format!("{tool} {}", env!("CARGO_PKG_VERSION")))?;
            Ok(0)
        }
        [first, second] if first == "help" || second == "--help" || second == "-h" => {
            let command = if first == "help" { second } else { first };
            print_output(&help(tool, Some(&command.to_string_lossy()))?)?;
            Ok(0)
        }
        [command, action, options @ ..] if command == "pkg" => {
            if action == "build" {
                #[cfg(feature = "native")]
                {
                    let (directory, flags) = package_directory(options);
                    let options = package_compiler_options(flags)?;
                    if let Some(compiler) = options.compiler {
                        return build_with_doom(
                            tool,
                            directory,
                            compiler,
                            options.std_dir,
                            &options.remaining,
                        );
                    }
                    let graph = crate::package::Graph::resolve_locked(directory)?;
                    return build(tool, graph.entry(), &options.remaining, Some(&graph));
                }
                #[cfg(not(feature = "native"))]
                return Err("error: native backend was disabled at build time".into());
            }
            if action == "emit" || action == "plan" {
                let (directory, output) = match options {
                    [flag, output] if flag == "-o" => (Path::new("."), Path::new(output)),
                    [directory, flag, output] if flag == "-o" => {
                        (Path::new(directory), Path::new(output))
                    }
                    _ => return Err(help(tool, Some("pkg"))?),
                };
                if action == "plan" {
                    require_extension(output, "dpm")?;
                    let graph = crate::package::Graph::resolve_locked(directory)?;
                    write_artifact(output, &graph.plan()?)?;
                    return Ok(0);
                }
                require_extension(output, "dvm")?;
                return package(PackageAction::Emit(output), directory);
            }
            if action == "publish" {
                let (directory, flags) = package_directory(options);
                let options = package_compiler_options(flags)?;
                if !options.remaining.is_empty() {
                    return Err(help(tool, Some("pkg"))?);
                }
                let release = match options.compiler {
                    Some(compiler) => crate::registry::publish_with(|stage, registry| {
                        let mut command = std::process::Command::new(compiler);
                        command
                            .args(["pkg", "stage-release"])
                            .arg(directory)
                            .arg(stage)
                            .arg(registry);
                        invoke_package_compiler(&mut command, options.std_dir)
                    })?,
                    None => crate::registry::publish(directory)?,
                };
                print_output(&format!("published {}", release.display()))?;
                return Ok(0);
            }
            let directory = match options {
                [] => Path::new("."),
                [directory] => Path::new(directory),
                _ => return Err(help(tool, Some("pkg"))?),
            };
            let action = match action.to_str() {
                Some("lock") => PackageAction::Lock,
                Some("check") => PackageAction::Check,
                Some("run") => PackageAction::Run,
                _ => return Err(help(tool, Some("pkg"))?),
            };
            package(action, directory)
        }
        [command] if command == "lsp" => crate::language_server::run(),
        [command, file, options @ ..] if command == "fmt" => {
            format_file(tool, Path::new(file), options)
        }
        [command, file] if command == "deps" => {
            use std::fmt::Write as _;
            let mut sources = Sources::default();
            let dependencies = project::dependencies(&mut sources, Path::new(file))
                .map_err(|error| error.render(&sources))?;
            let mut listing = String::new();
            for dependency in dependencies {
                write!(
                    listing,
                    "{:?}\t{:?}\t",
                    dependency.importer, dependency.specifier
                )
                .unwrap();
                match dependency.target {
                    project::DependencyTarget::File(path) => writeln!(listing, "{path:?}").unwrap(),
                    project::DependencyTarget::Bundled => writeln!(listing, "bundled").unwrap(),
                }
            }
            io::stdout()
                .lock()
                .write_all(listing.as_bytes())
                .map_err(|error| format!("error: {error}"))?;
            Ok(0)
        }
        [command, file, options @ ..] if command == "check" => {
            let mode = match options {
                [] => "auto",
                [flag, mode] if flag == "--compiler-device" => {
                    mode.to_str().ok_or("invalid compiler device")?
                }
                _ => return Err(help(tool, Some("check"))?),
            };
            let device = crate::lexer::Device::new(mode)?;
            let mut sources = Sources::default();
            project::check_on(&mut sources, Path::new(file), device)
                .map_err(|error| error.render(&sources))?;
            Ok(0)
        }
        [command, file, options @ ..] if command == "run" => run_path(Path::new(file), options),
        #[cfg(feature = "native")]
        [command, file, options @ ..] if command == "build" => {
            build(tool, Path::new(file), options, None)
        }
        #[cfg(not(feature = "native"))]
        [command, ..] if command == "build" => {
            Err("error: native backend was disabled at build time".into())
        }
        [command, flag, kind, file, options @ ..]
            if command == "emit" && flag == "--kind" && kind == "tokens" =>
        {
            let path = Path::new(file);
            require_extension(path, "dm")?;
            let mut sources = Sources::default();
            let source = sources
                .load(path)
                .map_err(|error| path_error(path, error))?;
            let (device, options) = match options {
                [flag, mode, rest @ ..] if flag == "--compiler-device" => {
                    let mode = mode.to_str().ok_or("invalid compiler device")?;
                    (crate::lexer::Device::new(mode)?, rest)
                }
                _ => (crate::lexer::Device::new("auto")?, options),
            };
            let tokens = device.lex(source).map_err(|error| source.render(&error))?;
            let mut listing = String::new();
            for token in tokens {
                use std::fmt::Write as _;
                writeln!(
                    listing,
                    "{}..{}\t{:?}\t{:?}",
                    token.span.start,
                    token.span.end,
                    token.kind,
                    source.slice(token.span).unwrap()
                )
                .unwrap();
            }
            match options {
                [] => print_output(listing.trim_end())?,
                [flag, out] if flag == "-o" => write_artifact(Path::new(out), listing.as_bytes())?,
                _ => {
                    return Err(format!(
                        "error: unsupported emit options\n{}",
                        help(tool, Some("emit"))?
                    ));
                }
            }
            Ok(0)
        }
        [command, flag, kind, file, options @ ..]
            if command == "emit" && flag == "--kind" && kind == "c-header" =>
        {
            let path = Path::new(file);
            let header = if path.extension().is_some_and(|ext| ext == "dli") {
                crate::c_abi::link_header(&load_link_ir(path)?)
            } else {
                let checked = check(&mut Sources::default(), path)?;
                crate::c_abi::header(&checked)
            };
            match options {
                [] => print_output(header.trim_end())?,
                [flag, out] if flag == "-o" => {
                    let path = Path::new(out);
                    require_extension(path, "h")?;
                    write_artifact(path, header.as_bytes())?;
                }
                _ => {
                    return Err(format!(
                        "error: unsupported emit options\n{}",
                        help(tool, Some("emit"))?
                    ));
                }
            }
            Ok(0)
        }
        [command, flag, kind, file, options @ ..]
            if command == "emit" && flag == "--kind" && kind == "llvm-ir" =>
        {
            emit_llvm_ir(tool, Path::new(file), options)
        }
        [
            command,
            flag,
            kind,
            file,
            output_flag,
            out,
            cache_flag,
            directory,
        ] if command == "emit"
            && flag == "--kind"
            && kind == "bytecode"
            && output_flag == "-o"
            && cache_flag == "--cache-dir" =>
        {
            let path = Path::new(out);
            require_extension(path, "dvm")?;
            let bytes = crate::cache::emit(Path::new(file), Path::new(directory))?;
            write_artifact(path, &bytes)?;
            Ok(0)
        }
        [command, flag, kind, file, options @ ..] if command == "emit" && flag == "--kind" => {
            let mut sources = Sources::default();
            let program = ir::lower(&check(&mut sources, Path::new(file))?);
            match options {
                [] if kind == "ir" || kind == "bytecode" => {
                    if kind == "bytecode" {
                        verify::verify_portable(&program)?;
                    } else {
                        verify::verify(&program)?;
                    }
                    print_output(program.dump().trim_end())?;
                }
                [flag, out] if flag == "-o" && kind == "bytecode" => {
                    let path = Path::new(out);
                    require_extension(path, "dvm")?;
                    let bytes = bytecode::encode(&program)?;
                    write_artifact(path, &bytes)?;
                }
                [flag, out] if flag == "-o" && kind == "link-ir" => {
                    let path = Path::new(out);
                    require_extension(path, "dli")?;
                    let bytes = bytecode::encode_link_ir(&program)?;
                    write_artifact(path, &bytes)?;
                }
                [flag, out] if flag == "-o" && kind == "ir" => {
                    verify::verify(&program)?;
                    write_artifact(Path::new(out), program.dump().as_bytes())?;
                }
                _ => {
                    return Err(format!(
                        "error: unsupported emit mode or options\n{}",
                        help(tool, Some("emit"))?
                    ));
                }
            }
            Ok(0)
        }
        _ => Err(format!(
            "error: unsupported command or arguments. Run '{tool} help'."
        )),
    }
}

fn emit_llvm_ir(tool: &str, file: &Path, options: &[OsString]) -> Result<i32, String> {
    #[cfg(feature = "native")]
    {
        let checked = check(&mut Sources::default(), file)?;
        let mut program = ir::lower(&checked);
        crate::ssa::optimize(&mut program)?;
        let listing = crate::llvm::optimized_ir(&program)?;
        match options {
            [] => print_output(listing.trim_end())?,
            [flag, out] if flag == "-o" => {
                let path = Path::new(out);
                require_extension(path, "ll")?;
                write_artifact(path, listing.as_bytes())?;
            }
            _ => {
                return Err(format!(
                    "error: unsupported emit options\n{}",
                    help(tool, Some("emit"))?
                ));
            }
        }
        Ok(0)
    }
    #[cfg(not(feature = "native"))]
    {
        let _ = (tool, file, options);
        Err("LLVM IR emission requires the native feature".into())
    }
}

fn package_directory(options: &[OsString]) -> (&Path, &[OsString]) {
    match options {
        [directory, flags @ ..] if !directory.as_encoded_bytes().starts_with(b"-") => {
            (Path::new(directory), flags)
        }
        _ => (Path::new("."), options),
    }
}

struct PackageCompilerOptions<'a> {
    compiler: Option<&'a Path>,
    std_dir: Option<&'a Path>,
    remaining: Vec<OsString>,
}

fn package_compiler_options(mut flags: &[OsString]) -> Result<PackageCompilerOptions<'_>, String> {
    let mut compiler = None;
    let mut std_dir = None;
    let mut remaining = Vec::new();
    while let Some((flag, rest)) = flags.split_first() {
        let target = match flag.to_str() {
            Some("--compiler") => Some(&mut compiler),
            Some("--std-dir") => Some(&mut std_dir),
            _ => None,
        };
        if let Some(target) = target {
            let (value, rest) = rest
                .split_first()
                .ok_or_else(|| format!("{flag:?} requires a path"))?;
            if target.replace(Path::new(value)).is_some() {
                return Err(format!("duplicate package option {flag:?}"));
            }
            flags = rest;
        } else {
            remaining.push(flag.clone());
            if matches!(
                flag.to_str(),
                Some("-o" | "--link" | "--backend" | "--compiler-device")
            ) {
                let (value, rest) = rest
                    .split_first()
                    .ok_or_else(|| format!("{flag:?} requires a value"))?;
                remaining.push(value.clone());
                flags = rest;
            } else {
                flags = rest;
            }
        }
    }
    if std_dir.is_some() && compiler.is_none() {
        return Err("--std-dir requires --compiler".into());
    }
    Ok(PackageCompilerOptions {
        compiler,
        std_dir,
        remaining,
    })
}

fn invoke_package_compiler(
    command: &mut std::process::Command,
    std_dir: Option<&Path>,
) -> Result<(), String> {
    if let Some(std_dir) = std_dir {
        command.arg("--std-dir").arg(std_dir);
    }
    let output = command.output().map_err(|error| {
        format!(
            "could not invoke DOOM compiler {:?}: {error}",
            command.get_program()
        )
    })?;
    if !output.status.success() {
        return Err(format!(
            "DOOM compiler failed ({})
{}{}",
            output.status,
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        ));
    }
    Ok(())
}

#[cfg(feature = "native")]
fn build_with_doom(
    tool: &str,
    directory: &Path,
    compiler: &Path,
    std_dir: Option<&Path>,
    options: &[OsString],
) -> Result<i32, String> {
    let mut output = false;
    let mut cursor = options;
    while let Some((flag, rest)) = cursor.split_first() {
        if flag == "-o" {
            output = true;
        }
        cursor = if matches!(
            flag.to_str(),
            Some("-o" | "--link" | "--backend" | "--compiler-device")
        ) {
            &rest[1..]
        } else {
            rest
        };
    }
    if !output {
        return Err("native package builds with --compiler require -o OUTPUT".into());
    }
    let temp = tempfile::tempdir().map_err(|error| error.to_string())?;
    let artifact = temp.path().join("package.dli");
    let mut command = std::process::Command::new(compiler);
    command
        .args(["pkg", "emit"])
        .arg(directory)
        .arg("-o")
        .arg(&artifact)
        .args(["--kind", "link-ir"]);
    if let Some(registry) = std::env::var_os("DOOM_REGISTRY").filter(|value| !value.is_empty()) {
        command.arg("--registry").arg(registry);
    }
    invoke_package_compiler(&mut command, std_dir)?;
    build(tool, &artifact, options, None)
}

#[cfg(feature = "native")]
fn build(
    tool: &str,
    path: &Path,
    mut options: &[OsString],
    graph: Option<&crate::package::Graph>,
) -> Result<i32, String> {
    let mut object = false;
    let mut optimized = false;
    let mut backend = None;
    let mut lto = false;
    let mut device_mode = None;
    let mut output = None;
    let mut libraries = Vec::new();
    while let Some((flag, rest)) = options.split_first() {
        options = match (flag.to_str(), rest) {
            (Some("-o"), [value, rest @ ..]) if output.is_none() => {
                output = Some(std::path::PathBuf::from(value));
                rest
            }
            (Some("--link"), [value, rest @ ..]) => {
                libraries.push(std::path::PathBuf::from(value));
                rest
            }
            (Some("--compiler-device"), [value, rest @ ..]) if device_mode.is_none() => {
                device_mode = Some(value.to_str().ok_or("invalid compiler device")?);
                rest
            }
            (Some("--backend"), [value, rest @ ..]) if backend.is_none() => {
                backend = match value.to_str() {
                    Some("cranelift") => Some(false),
                    Some("llvm") => Some(true),
                    _ => return Err(format!("error: unknown native backend {value:?}")),
                };
                rest
            }
            (Some("--lto"), _) if !lto => {
                lto = true;
                rest
            }
            (Some("--object"), _) if !object => {
                object = true;
                rest
            }
            (Some("--release"), _) if !optimized => {
                optimized = true;
                rest
            }
            _ => {
                return Err(format!(
                    "error: unsupported build option {flag:?}\n{}",
                    help(tool, Some("build"))?
                ));
            }
        };
    }
    if object && !libraries.is_empty() {
        return Err("error: --link requires an executable build".into());
    }
    let output = output.unwrap_or_else(|| path.with_extension(if object { "o" } else { "" }));
    let mut program = if graph.is_none()
        && path
            .extension()
            .is_some_and(|ext| ext == "dvm" || ext == "dli")
    {
        if device_mode.is_some() {
            return Err("error: --compiler-device applies only to source builds".into());
        }
        if path.extension().is_some_and(|ext| ext == "dli") {
            load_link_ir(path)?
        } else {
            load_bytecode(path)?
        }
    } else {
        let mut sources = Sources::default();
        let device = crate::lexer::Device::new(device_mode.unwrap_or("auto"))?;
        let checked = match graph {
            Some(graph) => project::check_package(&mut sources, graph, device),
            None => project::check_on(&mut sources, path, device),
        }
        .map_err(|error| error.render(&sources))?;
        ir::lower(&checked)
    };
    if optimized {
        crate::ssa::optimize(&mut program)?;
    }
    let llvm = backend.unwrap_or(optimized);
    if lto && (!llvm || object) {
        return Err("error: --lto requires LLVM executable linking".into());
    }
    let build = if llvm {
        crate::llvm::build(&program, &output, object, optimized, lto, &libraries)
    } else {
        crate::native::build(&program, &output, object, optimized, &libraries)
    };
    build.map_err(|error| path_error(&output, error))?;
    Ok(0)
}

fn check(sources: &mut Sources, path: &Path) -> Result<semantic::Checked, String> {
    project::check_path(sources, path).map_err(|error| error.render(sources))
}

fn package(action: PackageAction<'_>, directory: &Path) -> Result<i32, String> {
    if matches!(action, PackageAction::Lock) {
        crate::package::Graph::resolve(directory)?.write_lock()?;
        return Ok(0);
    }
    let graph = crate::package::Graph::resolve_locked(directory)?;
    let mut sources = Sources::default();
    let checked = project::check_package(&mut sources, &graph, crate::lexer::Device::Cpu)
        .map_err(|error| error.render(&sources))?;
    match action {
        PackageAction::Check => Ok(0),
        PackageAction::Run => run(
            &ir::lower(&checked),
            graph.entry(),
            Some(&sources),
            &[],
            vm::DEFAULT_FUEL,
        ),
        PackageAction::Emit(output) => {
            write_artifact(output, &bytecode::encode(&ir::lower(&checked))?)?;
            Ok(0)
        }
        PackageAction::Lock => unreachable!(),
    }
}

fn run_path(path: &Path, options: &[OsString]) -> Result<i32, String> {
    let (fuel, remaining) = match options {
        [flag, amount, remaining @ ..] if flag == "--fuel" => (
            amount
                .to_str()
                .and_then(|amount| amount.parse::<usize>().ok())
                .filter(|&amount| amount > 0)
                .ok_or("error: --fuel requires a positive integer")?,
            remaining,
        ),
        _ => (vm::DEFAULT_FUEL, options),
    };
    let args = match remaining {
        [] => &[][..],
        [separator, args @ ..] if separator == "--" => args,
        _ => return Err("error: expected --fuel COUNT or -- before program arguments".into()),
    };
    if path.extension().is_some_and(|ext| ext == "dli") {
        return Err(path_error(path, "link IR requires native compilation"));
    }
    if path.extension().is_some_and(|ext| ext == "dvm") {
        let program = load_bytecode(path)?;
        run(&program, path, None, args, fuel)
    } else {
        let mut sources = Sources::default();
        let program = ir::lower(&check(&mut sources, path)?);
        run(&program, path, Some(&sources), args, fuel)
    }
}

fn load_bytecode(path: &Path) -> Result<Program, String> {
    bytecode::decode(&read_ir(path)?).map_err(|error| path_error(path, error))
}

fn load_link_ir(path: &Path) -> Result<Program, String> {
    bytecode::decode_link_ir(&read_ir(path)?).map_err(|error| path_error(path, error))
}

fn read_ir(path: &Path) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    File::open(path)
        .and_then(|file| {
            file.take(bytecode::MAX_BYTES as u64 + 1)
                .read_to_end(&mut bytes)
        })
        .map_err(|error| path_error(path, error))?;
    Ok(bytes)
}

fn run(
    program: &Program,
    path: &Path,
    sources: Option<&Sources>,
    args: &[OsString],
    fuel: usize,
) -> Result<i32, String> {
    vm::run_with_fuel(program, args, fuel).map_err(|error| match error {
        RunError::InvalidProgram(message) => path_error(path, message),
        RunError::Trap(diagnostic) => match sources {
            Some(sources) => sources.render(&diagnostic),
            None => format!(
                "{}: source file {} byte {}: error: {}",
                path.display(),
                diagnostic.span.file.0,
                diagnostic.span.start,
                diagnostic.message
            ),
        },
    })
}

fn require_extension(path: &Path, expected: &str) -> Result<(), String> {
    if path.extension().is_some_and(|ext| ext == expected) {
        return Ok(());
    }
    Err(path_error(path, format!("expected a .{expected} file")))
}

fn path_error(path: &Path, message: impl std::fmt::Display) -> String {
    format!("{}: error: {message}", path.display())
}

fn format_file(tool: &str, path: &Path, options: &[OsString]) -> Result<i32, String> {
    let mode = match options {
        [] => "",
        [mode] if mode == "--check" => "--check",
        [mode] if mode == "--write" => "--write",
        _ => return Err(help(tool, Some("fmt"))?),
    };
    require_extension(path, "dm")?;
    let path = path
        .canonicalize()
        .map_err(|error| path_error(path, error))?;
    if !path.is_file() {
        return Err(path_error(&path, "expected a regular source file"));
    }
    let mut sources = Sources::default();
    let source = sources
        .load(&path)
        .map_err(|error| path_error(&path, error))?;
    let formatted = crate::formatter::format(source, "    ").map_err(|errors| {
        errors
            .iter()
            .map(|error| source.render(error))
            .collect::<Vec<_>>()
            .join("\n")
    })?;
    match mode {
        "--check" if formatted != source.text() => Err(path_error(&path, "file needs formatting")),
        "--write" if formatted != source.text() => {
            let mut temp = tempfile::NamedTempFile::new_in(path.parent().unwrap())
                .map_err(|error| path_error(&path, error))?;
            temp.write_all(formatted.as_bytes())
                .map_err(|error| path_error(&path, error))?;
            let permissions = path
                .metadata()
                .map_err(|error| path_error(&path, error))?
                .permissions();
            temp.as_file()
                .set_permissions(permissions)
                .map_err(|error| path_error(&path, error))?;
            temp.persist(&path)
                .map_err(|error| path_error(&path, error))?;
            Ok(0)
        }
        "" => {
            io::stdout()
                .lock()
                .write_all(formatted.as_bytes())
                .map_err(|error| error.to_string())?;
            Ok(0)
        }
        _ => Ok(0),
    }
}

fn print_output(output: &str) -> Result<(), String> {
    writeln!(io::stdout().lock(), "{output}").map_err(|error| format!("error: {error}"))
}

fn write_artifact(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut file =
        tempfile::NamedTempFile::new_in(parent).map_err(|error| path_error(path, error))?;
    file.write_all(bytes)
        .map_err(|error| path_error(path, error))?;
    file.persist_noclobber(path)
        .map_err(|error| path_error(path, error))?;
    Ok(())
}
