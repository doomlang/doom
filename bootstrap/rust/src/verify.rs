//! Validate register types and definite initialization before execution.

use std::collections::{BTreeMap, HashMap};

use crate::{
    ir::{Op, Program, Register},
    lexer::Kind::*,
    semantic::Type,
    source::Diagnostic,
    syntax::Abi,
};

pub(crate) fn verify_portable(program: &Program) -> Result<(), String> {
    if let Some(function) = program.functions.iter().find(|f| f.abi == Abi::CImport) {
        return Err(format!(
            "C import '{}' requires native compilation",
            function.name
        ));
    }
    verify(program)
}

pub fn verify(program: &Program) -> Result<(), String> {
    if let Some(entry) = program.entry
        && program
            .functions
            .get(entry as usize)
            .is_none_or(|f| f.name != "main" || f.abi == Abi::CImport)
    {
        return Err("invalid program entry point".into());
    }
    let mut c_symbols = HashMap::new();
    for function in &program.functions {
        if function.params > function.registers.len()
            || function.registers.iter().any(|ty| {
                !matches!(
                    ty,
                    Type::I32
                        | Type::I64
                        | Type::Bool
                        | Type::File
                        | Type::FileStream
                        | Type::Buffer
                        | Type::BufferRef
                        | Type::BufferMut
                )
            })
            || function.results.len() > 64
            || function
                .results
                .iter()
                .any(|ty| !matches!(ty, Type::I32 | Type::I64 | Type::Bool))
            || function.abi != Abi::Doom && function.results.len() > 1
        {
            return Err(format!(
                "invalid register layout or empty code in {}",
                function.name
            ));
        }
        if function.abi != Abi::Doom {
            let params = &function.registers[..function.params];
            let results = function.results.as_slice();
            let definition = function.abi == Abi::CExport;
            if params.iter().chain(results).any(|ty| !ty.integer())
                || crate::c_abi::reserved_name(&function.name)
                || (function.name == "main"
                    && (!definition || !params.is_empty() || results != [Type::I32]))
            {
                return Err(format!("invalid C signature for '{}'", function.name));
            }
            let (prior_params, prior_results, defined) = c_symbols
                .entry(&function.name)
                .or_insert((params, results, false));
            if (*defined && definition) || *prior_params != params || *prior_results != results {
                return Err(format!("conflicting C symbol '{}'", function.name));
            }
            *defined |= definition;
        }
        if function.registers[function.params..]
            .iter()
            .any(|ty| ty.borrowed_buffer())
        {
            return Err("buffer borrows are only valid in parameter registers".into());
        }
        if function.registers[..function.params]
            .iter()
            .any(|ty| ty.owned())
        {
            return Err(format!(
                "file parameters are unsupported in {}",
                function.name
            ));
        }
        if function.abi == Abi::CImport
            && function.code.is_empty()
            && function.params == function.registers.len()
        {
            continue;
        }
        if function.abi == Abi::CImport || function.code.is_empty() {
            return Err(format!("invalid function body for {}", function.name));
        }
        let mut incoming = BTreeMap::new();
        let mut loop_headers: BTreeMap<usize, Vec<bool>> = function
            .code
            .iter()
            .enumerate()
            .filter_map(|(pc, instruction)| match instruction.op {
                Op::Jump(target) if (target as usize) < pc => Some((target as usize, Vec::new())),
                _ => None,
            })
            .collect();
        let mut current = Some(vec![false; function.registers.len()]);
        current.as_mut().unwrap()[..function.params].fill(true);
        let mut branch_work = 0usize;

        for (pc, instruction) in function.code.iter().enumerate() {
            let error = |message| {
                let diagnostic = Diagnostic::new(instruction.span, message);
                format!(
                    "{} instruction {pc} (source byte {}): {}",
                    function.name, diagnostic.span.start, diagnostic.message
                )
            };
            if let Some(other) = incoming.remove(&pc) {
                merge(&mut current, other, &function.registers).map_err(error)?;
            }
            let mut state = current
                .take()
                .ok_or_else(|| error("unreachable instruction"))?;
            if let Some(header) = loop_headers.get_mut(&pc) {
                branch_work = charge_branch(branch_work, state.len()).map_err(error)?;
                header.clone_from(&state);
            }
            let ty = |reg: Register| {
                function
                    .registers
                    .get(reg as usize)
                    .copied()
                    .ok_or_else(|| error("register out of bounds"))
            };
            let read = |reg| {
                let ty = ty(reg)?;
                if !state[reg as usize] {
                    return Err(error("read of uninitialized register"));
                }
                Ok(ty)
            };
            let require = |valid| {
                if valid {
                    Ok(())
                } else {
                    Err(error("invalid operand type"))
                }
            };
            let mut consumed = None;
            let mut dest_width = 1;
            let mut jump = None;
            let mut fallthrough = true;

            let dest = match &instruction.op {
                Op::Load(dest, value) => {
                    require(ty(*dest)? == value.ty())?;
                    Some(*dest)
                }
                Op::Copy(dest, src) => {
                    require(
                        !ty(*dest)?.owned()
                            && !ty(*dest)?.borrowed_buffer()
                            && ty(*dest)? == read(*src)?,
                    )?;
                    Some(*dest)
                }
                Op::SimdBinary(dest, _, lhs, rhs) => {
                    let range = |base: u32| {
                        base.checked_add(4)
                            .map(|end| base..end)
                            .ok_or_else(|| error("register out of bounds"))
                    };
                    for slot in range(*dest)? {
                        require(ty(slot)? == Type::I32)?;
                    }
                    for slot in range(*lhs)?.chain(range(*rhs)?) {
                        require(read(slot)? == Type::I32)?;
                    }
                    dest_width = 4;
                    Some(*dest)
                }
                Op::Unary(dest, op, src) => {
                    let source = read(*src)?;
                    require(
                        ty(*dest)? == source
                            && match op {
                                Minus => source.integer(),
                                Bang => source == Type::Bool,
                                _ => false,
                            },
                    )?;
                    Some(*dest)
                }
                Op::Binary(dest, op, a, b) => {
                    let operand = read(*a)?;
                    let result = ty(*dest)?;
                    require(
                        operand == read(*b)?
                            && match op {
                                Plus | Minus | Star | Slash | Percent => {
                                    operand.integer() && result == operand
                                }
                                Less | LessEqual | Greater | GreaterEqual => {
                                    operand.integer() && result == Type::Bool
                                }
                                EqualEqual | BangEqual => {
                                    !operand.owned()
                                        && !operand.borrowed_buffer()
                                        && result == Type::Bool
                                }
                                _ => false,
                            },
                    )?;
                    Some(*dest)
                }
                Op::Cast(dest, src) => {
                    require(ty(*dest)?.integer() && read(*src)?.integer())?;
                    Some(*dest)
                }
                Op::Index {
                    dest,
                    base,
                    length,
                    index,
                } => {
                    require(ty(*dest)? == Type::I32 && read(*index)? == Type::I32)?;
                    let end = base
                        .checked_add(*length)
                        .filter(|&end| {
                            (end as usize) <= function.registers.len()
                                && (1..=1024).contains(length)
                        })
                        .ok_or_else(|| error("invalid indexed register range"))?;
                    branch_work = charge_branch(branch_work, *length as usize).map_err(error)?;
                    for register in *base..end {
                        require(read(register)? == Type::I32)?;
                    }
                    Some(*dest)
                }
                Op::OpenFile { dest, path, .. } => {
                    require(ty(*dest)? == Type::File && !state[*dest as usize])?;
                    if path.is_empty() || path.len() > 4096 || path.as_bytes().contains(&0) {
                        return Err(error("invalid file path"));
                    }
                    Some(*dest)
                }
                Op::MoveOwner(dest, source) => {
                    require(
                        ty(*dest)?.owned()
                            && !state[*dest as usize]
                            && read(*source)? == ty(*dest)?,
                    )?;
                    consumed = Some(*source);
                    Some(*dest)
                }
                Op::OpenStream { dest, path, .. } => {
                    require(
                        ty(*dest)? == Type::FileStream
                            && !state[*dest as usize]
                            && read(*path)?.readable_buffer(),
                    )?;
                    Some(*dest)
                }
                Op::StreamStatus(dest, stream) => {
                    require(ty(*dest)? == Type::I32 && read(*stream)? == Type::FileStream)?;
                    Some(*dest)
                }
                Op::ReadChunk {
                    dest,
                    stream,
                    limit,
                    output,
                } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*stream)? == Type::FileStream
                            && read(*limit)? == Type::I32
                            && read(*output)?.writable_buffer(),
                    )?;
                    Some(*dest)
                }
                Op::WriteChunk {
                    dest,
                    stream,
                    input,
                    start,
                    end,
                } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*stream)? == Type::FileStream
                            && read(*input)?.readable_buffer()
                            && read(*start)? == Type::I32
                            && read(*end)? == Type::I32,
                    )?;
                    Some(*dest)
                }
                Op::ReadFile(dest, file) => {
                    require(ty(*dest)? == Type::I32 && read(*file)? == Type::File)?;
                    Some(*dest)
                }
                Op::WriteFile(file, source) => {
                    require(read(*file)? == Type::File && read(*source)? == Type::I32)?;
                    None
                }
                Op::TryReadFile {
                    dest,
                    path,
                    limit,
                    output,
                } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*path)?.readable_buffer()
                            && read(*limit)? == Type::I32
                            && read(*output)?.writable_buffer()
                            && path != output,
                    )?;
                    Some(*dest)
                }
                Op::Sha256Parts {
                    dest,
                    input,
                    output,
                } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*input)?.readable_buffer()
                            && read(*output)?.writable_buffer()
                            && input != output,
                    )?;
                    Some(*dest)
                }
                Op::Sha256Bytes {
                    dest,
                    input,
                    output,
                } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*input)?.readable_buffer()
                            && read(*output)?.writable_buffer()
                            && input != output,
                    )?;
                    Some(*dest)
                }
                Op::TryCreateDirectory(dest, path) => {
                    require(ty(*dest)? == Type::I32 && read(*path)?.readable_buffer())?;
                    Some(*dest)
                }
                Op::TryListDir { dest, path, output } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*path)?.readable_buffer()
                            && read(*output)?.writable_buffer()
                            && path != output,
                    )?;
                    Some(*dest)
                }
                Op::TryCanonicalPath { dest, path, output } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*path)?.readable_buffer()
                            && read(*output)?.writable_buffer()
                            && path != output,
                    )?;
                    Some(*dest)
                }
                Op::TryWriteFile { dest, path, input } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*path)?.readable_buffer()
                            && read(*input)?.readable_buffer(),
                    )?;
                    Some(*dest)
                }
                Op::TryReplaceFile { dest, path, input } => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*path)?.readable_buffer()
                            && read(*input)?.readable_buffer(),
                    )?;
                    Some(*dest)
                }
                Op::DropOwner(file) => {
                    require(read(*file)?.owned())?;
                    consumed = Some(*file);
                    None
                }
                Op::CanonicalPath(dest, path) => {
                    require(
                        ty(*dest)? == Type::Buffer
                            && !state[*dest as usize]
                            && read(*path)?.readable_buffer(),
                    )?;
                    Some(*dest)
                }
                Op::ArgumentCount(dest) => {
                    require(ty(*dest)? == Type::I32)?;
                    Some(*dest)
                }
                Op::PrintBytes(buffer) => {
                    require(read(*buffer)?.readable_buffer())?;
                    None
                }
                Op::AppendLiteral { dest, output, text } => {
                    require(ty(*dest)? == Type::Bool && read(*output)?.writable_buffer())?;
                    if text.len() > 4096 || text.as_bytes().contains(&0) {
                        return Err(error("invalid buffer literal"));
                    }
                    Some(*dest)
                }
                Op::PrintLine(text) => {
                    if text.len() > 4096 || text.as_bytes().contains(&0) {
                        return Err("invalid println literal".into());
                    }
                    None
                }
                Op::Argument(dest, index) => {
                    require(
                        ty(*dest)? == Type::Buffer
                            && !state[*dest as usize]
                            && read(*index)? == Type::I32,
                    )?;
                    Some(*dest)
                }
                Op::RuntimePath { dest, buffer, .. } => {
                    require(
                        ty(*dest)? == Type::File
                            && !state[*dest as usize]
                            && read(*buffer)?.readable_buffer(),
                    )?;
                    Some(*dest)
                }
                Op::NewBuffer(dest) => {
                    require(ty(*dest)? == Type::Buffer && !state[*dest as usize])?;
                    Some(*dest)
                }
                Op::SetWord(buffer, offset, src) => {
                    require(
                        read(*buffer)?.writable_buffer()
                            && read(*offset)? == Type::I32
                            && read(*src)? == Type::I32,
                    )?;
                    None
                }
                Op::PushByte(buffer, src)
                | Op::PushWord(buffer, src)
                | Op::Truncate(buffer, src) => {
                    require(read(*buffer)?.writable_buffer() && read(*src)? == Type::I32)?;
                    None
                }
                Op::BufferByte(dest, buffer, index) | Op::ByteOrEof(dest, buffer, index) => {
                    require(
                        ty(*dest)? == Type::I32
                            && read(*buffer)?.readable_buffer()
                            && read(*index)? == Type::I32,
                    )?;
                    Some(*dest)
                }
                Op::BufferLen(dest, buffer) => {
                    require(ty(*dest)? == Type::I32 && read(*buffer)?.readable_buffer())?;
                    Some(*dest)
                }
                Op::Call(dest, callee, args) => {
                    let callee = program
                        .functions
                        .get(*callee as usize)
                        .ok_or_else(|| error("callee out of bounds"))?;
                    let params = callee
                        .registers
                        .get(..callee.params)
                        .ok_or_else(|| error("invalid callee signature"))?;
                    if args.len() != params.len() {
                        return Err(error("invalid argument count"));
                    }
                    let mut borrows = BTreeMap::new();
                    for (&arg, &param) in args.iter().zip(params) {
                        let source = read(arg)?;
                        require(match param {
                            Type::BufferRef => source.readable_buffer(),
                            Type::BufferMut => source.writable_buffer(),
                            _ => source == param,
                        })?;
                        if param.borrowed_buffer() {
                            let exclusive = param == Type::BufferMut;
                            if borrows
                                .insert(arg, exclusive)
                                .is_some_and(|previous| previous || exclusive)
                            {
                                return Err(error(
                                    "exclusive buffer argument aliases another argument",
                                ));
                            }
                        }
                    }
                    check_results(*dest, &callee.results, ty, error)?;
                    dest_width = callee.results.len() as u32;
                    *dest
                }
                Op::Branch { test, target, .. } => {
                    require(read(*test)? == Type::Bool)?;
                    jump = Some(*target);
                    None
                }
                Op::Jump(target) => {
                    jump = Some(*target);
                    fallthrough = false;
                    None
                }
                Op::Return(value) => {
                    check_results(*value, &function.results, read, error)?;
                    if state
                        .iter()
                        .zip(&function.registers)
                        .any(|(&live, &ty)| live && ty.owned())
                    {
                        return Err(error("return leaves an owned file open"));
                    }
                    fallthrough = false;
                    None
                }
            };
            if let Some(source) = consumed {
                state[source as usize] = false;
            }
            if let Some(dest) = dest {
                state[dest as usize..(dest + dest_width) as usize].fill(true);
            }
            if let Some(target) = jump {
                let target = target as usize;
                if target >= function.code.len() || target == pc {
                    return Err(error("invalid jump target"));
                }
                branch_work = charge_branch(branch_work, state.len()).map_err(error)?;
                if target < pc {
                    let header = loop_headers
                        .get(&target)
                        .filter(|_| matches!(instruction.op, Op::Jump(_)))
                        .ok_or_else(|| error("backward edges require an unconditional jump"))?;
                    if header.iter().zip(&state).zip(&function.registers).any(
                        |((&required, &initialized), &ty)| {
                            if ty.owned() {
                                required != initialized
                            } else {
                                required && !initialized
                            }
                        },
                    ) {
                        return Err(error("backward edge can leave a register uninitialized"));
                    }
                } else {
                    merge(
                        incoming.entry(target).or_insert(None),
                        Some(state.clone()),
                        &function.registers,
                    )
                    .map_err(error)?;
                }
            }
            if fallthrough {
                if pc + 1 == function.code.len() {
                    return Err(error("control falls off the end"));
                }
                current = Some(state);
            }
        }
    }
    Ok(())
}

fn check_results(
    base: Option<Register>,
    types: &[Type],
    lookup: impl Fn(Register) -> Result<Type, String>,
    error: impl Fn(&'static str) -> String,
) -> Result<(), String> {
    match (base, types.is_empty()) {
        (None, true) => Ok(()),
        (Some(base), false) => {
            for (offset, &ty) in types.iter().enumerate() {
                let register = base
                    .checked_add(offset as u32)
                    .ok_or_else(|| error("result register out of bounds"))?;
                if lookup(register)? != ty {
                    return Err(error("invalid result register type"));
                }
            }
            Ok(())
        }
        _ => Err(error("invalid result register range")),
    }
}

fn charge_branch(work: usize, registers: usize) -> Result<usize, &'static str> {
    let work = work.saturating_add(registers);
    if work > 16 * 1024 * 1024 {
        return Err("branch verification budget exceeded");
    }
    Ok(work)
}

fn merge(
    current: &mut Option<Vec<bool>>,
    incoming: Option<Vec<bool>>,
    types: &[Type],
) -> Result<(), &'static str> {
    if let Some(incoming) = incoming {
        if let Some(current) = current {
            for ((known, incoming), &ty) in current.iter_mut().zip(incoming).zip(types) {
                if ty.owned() && *known != incoming {
                    return Err("inconsistent file ownership at control-flow join");
                }
                *known &= incoming;
            }
        } else {
            *current = Some(incoming);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ir::{Value, lower},
        semantic::check,
        source::Sources,
    };
    use std::path::Path;

    #[test]
    fn rejects_values_initialized_on_only_one_predecessor() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("join.dm"),
                "function main(): i32 { return 1; }".into(),
            )
            .unwrap();
        let mut program = lower(&check(source).unwrap());
        let function = &mut program.functions[0];
        let span = function.code[0].span;
        function.registers.push(Type::Bool);
        function.code = [
            Op::Load(1, Value::Bool(true)),
            Op::Branch {
                test: 1,
                when: false,
                target: 3,
            },
            Op::Load(0, Value::I32(1)),
            Op::Return(Some(0)),
        ]
        .into_iter()
        .map(|op| crate::ir::Instruction { span, op })
        .collect();
        assert!(verify(&program).unwrap_err().contains("uninitialized"));
    }

    #[test]
    fn rejects_bytecode_that_duplicates_or_leaks_file_owners() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("owners.dm"),
                "function main(): i32 { return 1; }".into(),
            )
            .unwrap();
        let checked = check(source).unwrap();
        let open = || Op::OpenFile {
            dest: 1,
            path: "input".into(),
            write: false,
        };
        for (code, expected) in [
            (vec![open(), Op::Copy(2, 1)], "invalid operand type"),
            (
                vec![open(), Op::MoveOwner(2, 1), Op::ReadFile(0, 1)],
                "uninitialized",
            ),
            (
                vec![open(), Op::Load(0, Value::I32(1)), Op::Return(Some(0))],
                "leaves an owned file open",
            ),
            (
                vec![
                    Op::Load(3, Value::Bool(true)),
                    Op::Branch {
                        test: 3,
                        when: false,
                        target: 3,
                    },
                    open(),
                    Op::Load(0, Value::I32(1)),
                    Op::Return(Some(0)),
                ],
                "inconsistent file ownership",
            ),
            (
                vec![Op::Load(3, Value::Bool(true)), open(), Op::Jump(0)],
                "backward edge",
            ),
        ] {
            let mut program = lower(&checked);
            let function = &mut program.functions[0];
            let span = function.code[0].span;
            function
                .registers
                .extend([Type::File, Type::File, Type::Bool]);
            function.code = code
                .into_iter()
                .map(|op| crate::ir::Instruction { span, op })
                .collect();
            let error = verify(&program).unwrap_err();
            assert!(error.contains(expected), "{error}");
        }
    }

    #[test]
    fn rejects_recoverable_reads_with_an_aliased_or_scalar_destination() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("recoverable.dm"),
                "function main(): i32 { return 1; }".into(),
            )
            .unwrap();
        let mut program = lower(&check(source).unwrap());
        let function = &mut program.functions[0];
        let span = function.code[0].span;
        function
            .registers
            .extend([Type::Buffer, Type::Buffer, Type::I32]);
        function.code = [
            Op::NewBuffer(1),
            Op::NewBuffer(2),
            Op::Load(3, Value::I32(1)),
            Op::TryReadFile {
                dest: 0,
                path: 1,
                limit: 3,
                output: 2,
            },
            Op::DropOwner(1),
            Op::DropOwner(2),
            Op::Return(Some(0)),
        ]
        .into_iter()
        .map(|op| crate::ir::Instruction { span, op })
        .collect();
        verify(&program).unwrap();
        for output in [1, 3] {
            program.functions[0].code[3].op = Op::TryReadFile {
                dest: 0,
                path: 1,
                limit: 3,
                output,
            };
            assert!(
                verify(&program)
                    .unwrap_err()
                    .contains("invalid operand type")
            );
        }
    }

    #[test]
    fn rejects_invalid_control_flow_and_registers() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("verify.dm"),
                "function main(): i32 { return 1; }".into(),
            )
            .unwrap();
        let checked = check(source).unwrap();
        for (op, expected) in [
            (Op::Jump(0), "invalid jump"),
            (Op::Return(Some(0)), "uninitialized"),
            (Op::Load(42, Value::I32(1)), "register out of bounds"),
            (Op::Load(0, Value::Bool(false)), "invalid operand type"),
        ] {
            let mut program = lower(&checked);
            program.functions[0].code[0].op = op;
            assert!(verify(&program).unwrap_err().contains(expected));
        }
    }
}
