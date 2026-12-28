use std::{
    collections::HashMap,
    ffi::OsString,
    fs::{File, OpenOptions},
    io::{Read, Write},
    rc::Rc,
};

use crate::{
    ir::{Function, Op, Program, Register, Value},
    semantic::Type,
    source::Diagnostic,
    verify::verify_portable,
};

const MAX_FRAMES: usize = 256;
const MAX_REGISTERS: usize = 1_000_000;
const MAX_BUFFER: usize = 1024 * 1024;
pub const DEFAULT_FUEL: usize = 10_000_000;

#[derive(Debug)]
pub enum RunError {
    InvalidProgram(String),
    Trap(Diagnostic),
}

struct Frame {
    function: usize,
    pc: usize,
    dest: Option<Register>,
    registers: Vec<Option<Value>>,
    files: HashMap<Register, File>,
    streams: HashMap<Register, Result<File, FileStatus>>,
    buffers: HashMap<Register, Rc<Vec<u8>>>,
    exclusive: Vec<(Register, Register)>,
}

impl Frame {
    fn new(index: usize, function: &Function, dest: Option<Register>) -> Self {
        Self {
            function: index,
            pc: 0,
            dest,
            registers: vec![None; function.registers.len()],
            files: HashMap::new(),
            streams: HashMap::new(),
            buffers: HashMap::new(),
            exclusive: Vec::new(),
        }
    }

    fn read(&self, reg: Register) -> Value {
        self.registers[reg as usize].expect("verified initialized register")
    }

    fn write(&mut self, reg: Register, value: Value) {
        self.registers[reg as usize] = Some(value);
    }
}

pub fn run(program: &Program) -> Result<i32, RunError> {
    run_with_args(program, &[])
}

pub fn run_with_args(program: &Program, args: &[OsString]) -> Result<i32, RunError> {
    run_with_fuel(program, args, DEFAULT_FUEL)
}

pub fn run_with_fuel(program: &Program, args: &[OsString], budget: usize) -> Result<i32, RunError> {
    verify_portable(program).map_err(RunError::InvalidProgram)?;
    let main = program
        .entry
        .ok_or_else(|| RunError::InvalidProgram("missing entry function 'main'".into()))?
        as usize;
    let function = &program.functions[main];
    if function.params != 0 || function.results != [Type::I32] {
        return Err(RunError::InvalidProgram(
            "entry function must have signature main(): i32".into(),
        ));
    }
    let mut registers = function.registers.len();
    if registers > MAX_REGISTERS {
        return Err(RunError::InvalidProgram(
            "entry frame exceeds register limit".into(),
        ));
    }
    let mut stack = vec![Frame::new(main, function, None)];
    let mut fuel = budget.checked_sub(registers).ok_or_else(|| {
        RunError::InvalidProgram("VM instruction budget exceeded at entry".into())
    })?;
    loop {
        let depth = stack.len();
        let frame = stack.last_mut().unwrap();
        let function = &program.functions[frame.function];
        let instruction = &function.code[frame.pc];
        let trap = |message| RunError::Trap(Diagnostic::new(instruction.span, message));
        fuel = fuel
            .checked_sub(1)
            .ok_or_else(|| trap("VM instruction budget exceeded"))?;
        frame.pc += 1;
        match &instruction.op {
            Op::Load(dest, value) => frame.write(*dest, *value),
            Op::Copy(dest, src) => frame.write(*dest, frame.read(*src)),
            Op::Unary(dest, op, src) => {
                let value = crate::ir::unary(*op, frame.read(*src)).map_err(trap)?;
                frame.write(*dest, value);
            }
            Op::Binary(dest, op, lhs, rhs) => {
                let value =
                    crate::ir::binary(*op, frame.read(*lhs), frame.read(*rhs)).map_err(trap)?;
                frame.write(*dest, value);
            }
            Op::Cast(dest, src) => {
                let raw = match frame.read(*src) {
                    Value::I32(value) => i64::from(value),
                    Value::I64(value) => value,
                    _ => unreachable!(),
                };
                let value = match function.registers[*dest as usize] {
                    Type::I32 => {
                        Value::I32(i32::try_from(raw).map_err(|_| trap("integer cast overflow"))?)
                    }
                    Type::I64 => Value::I64(raw),
                    _ => unreachable!(),
                };
                frame.write(*dest, value);
            }
            Op::SimdBinary(dest, op, lhs, rhs) => {
                use crate::ir::SimdOp;
                let values = std::array::from_fn::<_, 4, _>(|lane| {
                    let (Value::I32(a), Value::I32(b)) = (
                        frame.read(*lhs + lane as u32),
                        frame.read(*rhs + lane as u32),
                    ) else {
                        unreachable!()
                    };
                    Value::I32(match op {
                        SimdOp::Add => a.wrapping_add(b),
                        SimdOp::And => a & b,
                        SimdOp::Or => a | b,
                        SimdOp::Xor => a ^ b,
                    })
                });
                for (lane, value) in values.into_iter().enumerate() {
                    frame.write(*dest + lane as u32, value);
                }
            }
            Op::Index {
                dest,
                base,
                length,
                index,
            } => {
                let Value::I32(index) = frame.read(*index) else {
                    unreachable!()
                };
                let offset = u32::try_from(index)
                    .ok()
                    .filter(|offset| offset < length)
                    .ok_or_else(|| trap("index out of bounds"))?;
                frame.write(*dest, frame.read(*base + offset));
            }
            Op::OpenFile { dest, path, write } => {
                let file = open_file(path, *write, instruction.span)?;
                frame.files.insert(*dest, file);
            }
            Op::RuntimePath {
                dest,
                buffer,
                write,
            } => {
                let path = runtime_path(&frame.buffers[buffer])
                    .ok_or_else(|| trap("file path must be 1 to 4096 UTF-8 bytes without NUL"))?;
                let file = open_file(path, *write, instruction.span)?;
                frame.files.insert(*dest, file);
            }
            Op::OpenStream { dest, path, write } => {
                let stream = runtime_path(&frame.buffers[path])
                    .ok_or(FileStatus::InvalidInput)
                    .and_then(|path| open_host_file(path, *write).map_err(FileStatus::from));
                frame.streams.insert(*dest, stream);
            }
            Op::StreamStatus(dest, stream) => {
                let status = match frame.streams[stream] {
                    Ok(_) => FileStatus::Ok,
                    Err(status) => status,
                };
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::ReadChunk {
                dest,
                stream,
                limit,
                output,
            } => {
                let Value::I32(limit) = frame.read(*limit) else {
                    unreachable!()
                };
                let result = match frame.streams.get_mut(stream).unwrap() {
                    Err(status) => -(*status as i32),
                    Ok(file) => {
                        let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                            .expect("verified unique owner");
                        match usize::try_from(limit)
                            .ok()
                            .filter(|&limit| limit > 0 && limit <= MAX_BUFFER - output.len())
                        {
                            Some(limit) => {
                                fuel = fuel
                                    .checked_sub(limit)
                                    .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                                read_stream(file, output, limit)
                            }
                            None => -(FileStatus::InvalidInput as i32),
                        }
                    }
                };
                frame.write(*dest, Value::I32(result));
            }
            Op::WriteChunk {
                dest,
                stream,
                input,
                start,
                end,
            } => {
                let (Value::I32(start), Value::I32(end)) = (frame.read(*start), frame.read(*end))
                else {
                    unreachable!()
                };
                let result = match frame.streams.get_mut(stream).unwrap() {
                    Err(status) => -(*status as i32),
                    Ok(file) => {
                        let input = &frame.buffers[input];
                        if start < 0 || end <= start || end as usize > input.len() {
                            -(FileStatus::InvalidInput as i32)
                        } else {
                            let bytes = &input[start as usize..end as usize];
                            fuel = fuel
                                .checked_sub(bytes.len())
                                .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                            write_stream(file, bytes)
                        }
                    }
                };
                frame.write(*dest, Value::I32(result));
            }
            Op::Sha256Parts {
                dest,
                input,
                output,
            } => {
                let status = if frame.buffers[output].len() > MAX_BUFFER - 32 {
                    FileStatus::LimitExceeded
                } else {
                    match hash_parts(&frame.buffers[input], &mut fuel) {
                        Ok(digest) => {
                            let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                                .expect("verified unique owner");
                            if output.try_reserve(digest.len()).is_err() {
                                FileStatus::Io
                            } else {
                                output.extend_from_slice(&digest);
                                FileStatus::Ok
                            }
                        }
                        Err(BoundedReadError::Status(status)) => status,
                        Err(BoundedReadError::Budget) => {
                            return Err(trap("VM instruction budget exceeded"));
                        }
                    }
                };
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::Sha256Bytes {
                dest,
                input,
                output,
            } => {
                use sha2::{Digest, Sha256};
                let output_len = frame.buffers[output].len();
                let status = if output_len > MAX_BUFFER - 32 {
                    FileStatus::LimitExceeded
                } else {
                    let bytes = &frame.buffers[input];
                    fuel = fuel
                        .checked_sub(bytes.len())
                        .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                    let digest = Sha256::digest(bytes.as_slice());
                    let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                        .expect("verified unique owner");
                    if output.try_reserve(digest.len()).is_err() {
                        FileStatus::Io
                    } else {
                        output.extend_from_slice(&digest);
                        FileStatus::Ok
                    }
                };
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::TryCreateDirectory(dest, path) => {
                let status = runtime_path(&frame.buffers[path])
                    .ok_or(FileStatus::InvalidInput)
                    .and_then(|path| std::fs::create_dir(path).map_err(FileStatus::from))
                    .err()
                    .unwrap_or(FileStatus::Ok);
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::TryListDir { dest, path, output } => {
                let path = Rc::clone(&frame.buffers[path]);
                let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                    .expect("verified unique owner");
                let start = output.len();
                let status = match runtime_path(&path) {
                    Some(path) => list_directory(path, output),
                    None => Err(FileStatus::InvalidInput),
                };
                if status.is_err() {
                    output.truncate(start);
                }
                fuel = fuel
                    .checked_sub(output.len() - start)
                    .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                frame.write(
                    *dest,
                    Value::I32(status.err().unwrap_or(FileStatus::Ok) as i32),
                );
            }
            Op::TryCanonicalPath { dest, path, output } => {
                let path = runtime_path(&frame.buffers[path])
                    .ok_or(FileStatus::InvalidInput)
                    .and_then(|path| std::fs::canonicalize(path).map_err(FileStatus::from));
                let status = match path {
                    Ok(path) => {
                        let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                            .expect("verified unique owner");
                        append_canonical_path(&path, output)
                    }
                    Err(status) => status,
                };
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::TryReadFile {
                dest,
                path,
                limit,
                output,
            } => {
                let Value::I32(limit) = frame.read(*limit) else {
                    unreachable!()
                };
                let path = Rc::clone(&frame.buffers[path]);
                let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                    .expect("verified unique owner");
                let limit = usize::try_from(limit)
                    .ok()
                    .filter(|&limit| limit <= MAX_BUFFER - output.len());
                let status = if let (Some(limit), Some(path)) = (limit, runtime_path(&path)) {
                    let start = output.len();
                    match read_bounded_file(path, limit, output, &mut fuel) {
                        Ok(()) => FileStatus::Ok,
                        Err(BoundedReadError::Status(status)) => {
                            output.truncate(start);
                            status
                        }
                        Err(BoundedReadError::Budget) => {
                            return Err(trap("VM instruction budget exceeded"));
                        }
                    }
                } else {
                    FileStatus::InvalidInput
                };
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::TryWriteFile { dest, path, input } | Op::TryReplaceFile { dest, path, input } => {
                let status = if let Some(path) = runtime_path(&frame.buffers[path]) {
                    let bytes = &frame.buffers[input];
                    fuel = fuel
                        .checked_sub(bytes.len())
                        .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                    if matches!(instruction.op, Op::TryReplaceFile { .. }) {
                        replace_file(path, bytes)
                    } else {
                        write_new_file(path, bytes)
                    }
                } else {
                    FileStatus::InvalidInput
                };
                frame.write(*dest, Value::I32(status as i32));
            }
            Op::CanonicalPath(dest, source) => {
                let path = runtime_path(&frame.buffers[source])
                    .ok_or_else(|| trap("file path must be 1 to 4096 UTF-8 bytes without NUL"))?;
                let canonical = std::fs::canonicalize(path).map_err(|error| {
                    RunError::Trap(Diagnostic::new(
                        instruction.span,
                        format!("cannot resolve '{path}': {error}"),
                    ))
                })?;
                let bytes = canonical
                    .to_str()
                    .filter(|path| path.len() <= 4096)
                    .ok_or_else(|| trap("resolved path must be UTF-8 and at most 4096 bytes"))?
                    .as_bytes()
                    .to_vec();
                frame.buffers.insert(*dest, Rc::new(bytes));
            }
            Op::ArgumentCount(dest) => {
                let count = i32::try_from(args.len()).map_err(|_| trap("too many arguments"))?;
                frame.registers[*dest as usize] = Some(Value::I32(count));
            }
            Op::AppendLiteral { dest, output, text } => {
                let output = Rc::get_mut(frame.buffers.get_mut(output).unwrap())
                    .expect("verified unique owner");
                let fits = text.len() <= MAX_BUFFER - output.len();
                let appended = if fits {
                    fuel = fuel
                        .checked_sub(text.len())
                        .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                    if output.try_reserve(text.len()).is_ok() {
                        output.extend_from_slice(text.as_bytes());
                        true
                    } else {
                        false
                    }
                } else {
                    false
                };
                frame.write(*dest, Value::Bool(appended));
            }
            Op::PrintLine(_) | Op::PrintBytes(_) => {
                use std::io::Write;
                let (bytes, newline) = match &instruction.op {
                    Op::PrintLine(text) => (text.as_bytes(), true),
                    Op::PrintBytes(buffer) => {
                        let bytes = frame.buffers[buffer].as_slice();
                        fuel = fuel
                            .checked_sub(bytes.len())
                            .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                        (bytes, false)
                    }
                    _ => unreachable!(),
                };
                let mut out = std::io::stdout().lock();
                out.write_all(bytes)
                    .map_err(|_| trap("could not write to stdout"))?;
                if newline {
                    out.write_all(b"\n")
                        .map_err(|_| trap("could not write to stdout"))?;
                }
                out.flush().map_err(|_| trap("could not flush stdout"))?;
            }
            Op::Argument(dest, index) => {
                let Value::I32(index) = frame.read(*index) else {
                    unreachable!()
                };
                let bytes = usize::try_from(index)
                    .ok()
                    .and_then(|index| args.get(index))
                    .ok_or_else(|| trap("program argument index out of bounds"))?
                    .to_str()
                    .ok_or_else(|| trap("program argument is not UTF-8"))?
                    .as_bytes();
                if bytes.len() > MAX_BUFFER {
                    return Err(trap("byte buffer size limit exceeded"));
                }
                fuel = fuel
                    .checked_sub(bytes.len())
                    .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                frame.buffers.insert(*dest, Rc::new(bytes.to_vec()));
            }
            Op::MoveOwner(dest, source) => {
                if let Some(file) = frame.files.remove(source) {
                    frame.files.insert(*dest, file);
                } else if let Some(stream) = frame.streams.remove(source) {
                    frame.streams.insert(*dest, stream);
                } else {
                    let buffer = frame.buffers.remove(source).unwrap();
                    frame.buffers.insert(*dest, buffer);
                }
            }
            Op::ReadFile(dest, source) => {
                let mut byte = [0];
                let count = frame
                    .files
                    .get_mut(source)
                    .unwrap()
                    .read(&mut byte)
                    .map_err(|error| {
                        RunError::Trap(Diagnostic::new(
                            instruction.span,
                            format!("file read failed: {error}"),
                        ))
                    })?;
                frame.write(
                    *dest,
                    Value::I32(if count == 0 { -1 } else { i32::from(byte[0]) }),
                );
            }
            Op::WriteFile(file, source) => {
                let Value::I32(value) = frame.read(*source) else {
                    unreachable!()
                };
                let byte =
                    u8::try_from(value).map_err(|_| trap("file byte must be between 0 and 255"))?;
                frame
                    .files
                    .get_mut(file)
                    .unwrap()
                    .write_all(&[byte])
                    .map_err(|error| {
                        RunError::Trap(Diagnostic::new(
                            instruction.span,
                            format!("file write failed: {error}"),
                        ))
                    })?;
            }
            Op::DropOwner(file) => {
                if let Some(file) = frame.files.remove(file) {
                    drop(file);
                } else if let Some(stream) = frame.streams.remove(file) {
                    drop(stream);
                } else {
                    drop(frame.buffers.remove(file).unwrap());
                }
            }
            Op::NewBuffer(dest) => {
                frame.buffers.insert(*dest, Rc::new(Vec::new()));
            }
            Op::SetWord(buffer, offset, source) => {
                let Value::I32(offset) = frame.read(*offset) else {
                    unreachable!()
                };
                let Value::I32(value) = frame.read(*source) else {
                    unreachable!()
                };
                let start =
                    usize::try_from(offset).map_err(|_| trap("buffer word out of bounds"))?;
                let buffer = Rc::get_mut(frame.buffers.get_mut(buffer).unwrap())
                    .expect("verified unique owner");
                buffer
                    .get_mut(start..start + 4)
                    .ok_or_else(|| trap("buffer word out of bounds"))?
                    .copy_from_slice(&value.to_le_bytes());
            }
            Op::Truncate(buffer, length) => {
                let Value::I32(length) = frame.read(*length) else {
                    unreachable!()
                };
                let buffer = Rc::get_mut(frame.buffers.get_mut(buffer).unwrap())
                    .expect("verified unique owner");
                let length = usize::try_from(length)
                    .ok()
                    .filter(|&length| length <= buffer.len())
                    .ok_or_else(|| trap("invalid buffer truncation length"))?;
                buffer.truncate(length);
            }
            Op::PushByte(buffer, src) | Op::PushWord(buffer, src) => {
                let Value::I32(value) = frame.read(*src) else {
                    unreachable!()
                };
                let bytes = value.to_le_bytes();
                let count = if matches!(instruction.op, Op::PushWord(..)) {
                    4
                } else {
                    u8::try_from(value)
                        .map_err(|_| trap("buffer byte must be between 0 and 255"))?;
                    1
                };
                let buffer = Rc::get_mut(frame.buffers.get_mut(buffer).unwrap())
                    .expect("verified unique owner");
                if buffer.len() + count > MAX_BUFFER {
                    return Err(trap("byte buffer size limit exceeded"));
                }
                buffer
                    .try_reserve(count)
                    .map_err(|_| trap("could not grow byte buffer"))?;
                buffer.extend_from_slice(&bytes[..count]);
            }
            Op::BufferByte(dest, buffer, index) | Op::ByteOrEof(dest, buffer, index) => {
                let Value::I32(index) = frame.read(*index) else {
                    unreachable!()
                };
                let index =
                    usize::try_from(index).map_err(|_| trap("buffer index out of bounds"))?;
                let value = match frame.buffers[buffer].get(index) {
                    Some(&byte) => i32::from(byte),
                    None if matches!(instruction.op, Op::ByteOrEof(..)) => -1,
                    None => return Err(trap("buffer index out of bounds")),
                };
                frame.write(*dest, Value::I32(value));
            }
            Op::BufferLen(dest, buffer) => {
                frame.write(*dest, Value::I32(frame.buffers[buffer].len() as i32));
            }
            Op::Call(dest, index, args) => {
                let index = *index as usize;
                let callee = &program.functions[index];
                if depth == MAX_FRAMES {
                    return Err(trap("VM call depth limit exceeded"));
                }
                registers += callee.registers.len();
                if registers > MAX_REGISTERS {
                    return Err(trap("VM register budget exceeded"));
                }
                fuel = fuel
                    .checked_sub(callee.registers.len())
                    .ok_or_else(|| trap("VM instruction budget exceeded"))?;
                let mut next = Frame::new(index, callee, *dest);
                for (slot, &arg) in args.iter().enumerate() {
                    match callee.registers[slot] {
                        Type::BufferRef => {
                            next.buffers
                                .insert(slot as u32, Rc::clone(&frame.buffers[&arg]));
                        }
                        Type::BufferMut => {
                            next.buffers
                                .insert(slot as u32, frame.buffers.remove(&arg).unwrap());
                            next.exclusive.push((slot as u32, arg));
                        }
                        _ => next.registers[slot] = Some(frame.read(arg)),
                    }
                }
                stack.push(next);
            }
            Op::Branch { test, when, target } => {
                if frame.read(*test) == Value::Bool(*when) {
                    frame.pc = *target as usize;
                }
            }
            Op::Jump(target) => frame.pc = *target as usize,
            Op::Return(value) => {
                let mut finished = stack.pop().unwrap();
                registers -= finished.registers.len();
                if let Some(caller) = stack.last_mut() {
                    for (callee, source) in finished.exclusive.drain(..) {
                        caller
                            .buffers
                            .insert(source, finished.buffers.remove(&callee).unwrap());
                    }
                    if let Some(dest) = finished.dest {
                        let source = value.unwrap();
                        for offset in 0..function.results.len() as u32 {
                            caller.write(dest + offset, finished.read(source + offset));
                        }
                    }
                } else {
                    let Value::I32(exit) = finished.read(value.unwrap()) else {
                        unreachable!()
                    };
                    return Ok(exit);
                }
            }
        }
    }
}

#[repr(i32)]
#[derive(Clone, Copy)]
enum FileStatus {
    Ok = 0,
    NotFound = 1,
    AlreadyExists = 2,
    PermissionDenied = 3,
    InvalidInput = 4,
    LimitExceeded = 5,
    Io = 6,
}

impl From<std::io::Error> for FileStatus {
    fn from(error: std::io::Error) -> Self {
        use std::io::ErrorKind;
        match error.kind() {
            ErrorKind::NotFound => Self::NotFound,
            ErrorKind::AlreadyExists => Self::AlreadyExists,
            ErrorKind::PermissionDenied => Self::PermissionDenied,
            _ => Self::Io,
        }
    }
}

fn runtime_path(bytes: &[u8]) -> Option<&str> {
    std::str::from_utf8(bytes)
        .ok()
        .filter(|path| !path.is_empty() && path.len() <= 4096 && !path.as_bytes().contains(&0))
}

fn list_directory(path: &str, output: &mut Vec<u8>) -> Result<(), FileStatus> {
    for entry in std::fs::read_dir(path)? {
        let entry = entry?;
        let filename = entry.file_name();
        let name = filename
            .to_str()
            .ok_or(FileStatus::InvalidInput)?
            .as_bytes();
        let kind = entry.file_type()?;
        let tag = if kind.is_file() {
            1
        } else if kind.is_dir() {
            2
        } else if kind.is_symlink() {
            3
        } else {
            4
        };
        let size = 5 + name.len();
        if size > MAX_BUFFER - output.len() {
            return Err(FileStatus::LimitExceeded);
        }
        output.try_reserve(size).map_err(|_| FileStatus::Io)?;
        output.push(tag);
        output.extend((name.len() as u32).to_le_bytes());
        output.extend(name);
    }
    Ok(())
}

fn append_canonical_path(path: &std::path::Path, output: &mut Vec<u8>) -> FileStatus {
    let Some(path) = path.to_str().filter(|path| path.len() <= 4096) else {
        return FileStatus::InvalidInput;
    };
    if path.len() > MAX_BUFFER - output.len() {
        return FileStatus::LimitExceeded;
    }
    if output.try_reserve(path.len()).is_err() {
        return FileStatus::Io;
    }
    output.extend_from_slice(path.as_bytes());
    FileStatus::Ok
}

enum BoundedReadError {
    Status(FileStatus),
    Budget,
}

impl From<FileStatus> for BoundedReadError {
    fn from(status: FileStatus) -> Self {
        Self::Status(status)
    }
}

fn hash_parts(mut parts: &[u8], fuel: &mut usize) -> Result<[u8; 32], BoundedReadError> {
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    let mut remaining = 16 * MAX_BUFFER;
    *fuel = fuel
        .checked_sub(parts.len())
        .ok_or(BoundedReadError::Budget)?;
    while !parts.is_empty() {
        let (header, rest) = parts.split_at_checked(5).ok_or(FileStatus::InvalidInput)?;
        let len = u32::from_le_bytes(header[1..].try_into().unwrap()) as usize;
        let (value, rest) = rest.split_at_checked(len).ok_or(FileStatus::InvalidInput)?;
        parts = rest;
        match header[0] {
            1 => hash.update(value),
            tag @ (2 | 3) => {
                let path = runtime_path(value).ok_or(FileStatus::InvalidInput)?;
                if !std::fs::symlink_metadata(path)
                    .map_err(FileStatus::from)?
                    .is_file()
                {
                    return Err(FileStatus::InvalidInput.into());
                }
                let mut file = File::open(path).map_err(FileStatus::from)?;
                let metadata = file.metadata().map_err(FileStatus::from)?;
                if !metadata.is_file() {
                    return Err(FileStatus::InvalidInput.into());
                }
                let size =
                    usize::try_from(metadata.len()).map_err(|_| FileStatus::LimitExceeded)?;
                if size > remaining || (tag == 3 && size > MAX_BUFFER) {
                    return Err(FileStatus::LimitExceeded.into());
                }
                remaining -= size;
                *fuel = fuel.checked_sub(size).ok_or(BoundedReadError::Budget)?;
                if tag == 3 {
                    hash.update(metadata.len().to_le_bytes());
                }
                let mut left = size;
                let mut chunk = [0; 8192];
                while left > 0 {
                    let count = left.min(chunk.len());
                    file.read_exact(&mut chunk[..count])
                        .map_err(FileStatus::from)?;
                    hash.update(&chunk[..count]);
                    left -= count;
                }
                if file.read(&mut chunk[..1]).map_err(FileStatus::from)? != 0 {
                    return Err(FileStatus::Io.into());
                }
            }
            _ => return Err(FileStatus::InvalidInput.into()),
        }
    }
    Ok(hash.finalize().into())
}

fn read_bounded_file(
    path: &str,
    limit: usize,
    output: &mut Vec<u8>,
    fuel: &mut usize,
) -> Result<(), BoundedReadError> {
    let mut file = File::open(path).map_err(FileStatus::from)?;
    let end = output.len() + limit;
    let mut bytes = [0; 8192];
    loop {
        // Read one byte past the smaller bound to distinguish EOF from a limit.
        let request = bytes
            .len()
            .min(end - output.len() + 1)
            .min(fuel.saturating_add(1));
        let count = match file.read(&mut bytes[..request]) {
            Ok(0) => return Ok(()),
            Ok(count) => count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(FileStatus::from(error).into()),
        };
        *fuel = fuel.checked_sub(count).ok_or(BoundedReadError::Budget)?;
        if count > end - output.len() {
            return Err(FileStatus::LimitExceeded.into());
        }
        output.try_reserve(count).map_err(|_| FileStatus::Io)?;
        output.extend_from_slice(&bytes[..count]);
    }
}

fn replace_file(path: &str, bytes: &[u8]) -> FileStatus {
    let path = std::path::Path::new(path);
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| std::path::Path::new("."));
    let write = || -> std::io::Result<()> {
        let mut staged = tempfile::NamedTempFile::new_in(parent)?;
        staged.write_all(bytes)?;
        staged.persist(path).map_err(|error| error.error)?;
        Ok(())
    };
    write().map_or_else(FileStatus::from, |_| FileStatus::Ok)
}

fn write_new_file(path: &str, bytes: &[u8]) -> FileStatus {
    let result = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .and_then(|mut file| file.write_all(bytes));
    result.map_or_else(FileStatus::from, |_| FileStatus::Ok)
}

fn read_stream(file: &mut File, output: &mut Vec<u8>, limit: usize) -> i32 {
    if output.try_reserve(limit).is_err() {
        return -(FileStatus::Io as i32);
    }
    let start = output.len();
    output.resize(start + limit, 0);
    let read = loop {
        match file.read(&mut output[start..]) {
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            result => break result,
        }
    };
    match read {
        Ok(count) => {
            output.truncate(start + count);
            count as i32
        }
        Err(error) => {
            output.truncate(start);
            -(FileStatus::from(error) as i32)
        }
    }
}

fn write_stream(file: &mut File, bytes: &[u8]) -> i32 {
    loop {
        match file.write(bytes) {
            Ok(0) => return -(FileStatus::Io as i32),
            Ok(count) => return count as i32,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return -(FileStatus::from(error) as i32),
        }
    }
}

fn open_host_file(path: &str, write: bool) -> std::io::Result<File> {
    if write {
        OpenOptions::new().write(true).create_new(true).open(path)
    } else {
        File::open(path)
    }
}

fn open_file(path: &str, write: bool, span: crate::source::Span) -> Result<File, RunError> {
    open_host_file(path, write).map_err(|error| {
        RunError::Trap(Diagnostic::new(
            span,
            format!("cannot open '{path}': {error}"),
        ))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ir::lower, semantic::check, source::Sources};
    use std::path::Path;

    fn execute(text: &str) -> Result<i32, RunError> {
        let mut sources = Sources::default();
        let source = sources.add(Path::new("vm.dm"), text.into()).unwrap();
        run(&lower(&check(source).unwrap()))
    }

    #[test]
    fn runs_fibonacci() {
        assert_eq!(
            execute(include_str!("../../../examples/fibonacci.dm")).unwrap(),
            55
        );
    }

    #[test]
    fn preserves_evaluation_order_and_short_circuits() {
        let source = "
            function take(a: i32, b: i32): i32 { return a * 10 + b; }
            function main(): i32 {
                let x = 1;
                if (false && (1 / 0 == 0) || true && 2 != 3) {
                    return take(x, x = 2);
                } else { return 0; }
            }";
        assert_eq!(execute(source).unwrap(), 12);
    }

    #[test]
    fn reports_arithmetic_and_call_depth_traps() {
        for (expr, expected) in [
            ("3 / 0", "division by zero"),
            ("2147483647 + 1", "integer arithmetic overflow"),
            ("-2147483648 / -1", "integer arithmetic overflow"),
            ("big() as i32", "integer cast overflow"),
            ("main()", "VM call depth limit exceeded"),
        ] {
            let text = format!(
                "function big(): i64 {{ return 2147483648; }} function main(): i32 {{ return {expr}; }}"
            );
            let RunError::Trap(error) = execute(&text).unwrap_err() else {
                panic!("expected trap");
            };
            assert_eq!(error.message, expected);
        }
    }
}
