use std::collections::{HashMap, HashSet};

mod checker;

use checker::Checker;

use crate::{
    ir::SimdOp,
    lexer::Kind::{self, *},
    parser::parse,
    source::{Diagnostic, FileId, Source, Span},
    syntax::{Abi, BindingType, NodeId, NodeKind, Tree},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Type {
    I32,
    I32x4,
    I64,
    Bool,
    Void,
    Struct(u32),
    Array(u32),
    Slice(u32),
    File,
    FileStream,
    Buffer,
    BufferRef,
    BufferMut,
}

impl std::fmt::Display for Type {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(match self {
            Self::I32 => "i32",
            Self::I32x4 => "i32x4",
            Self::I64 => "i64",
            Self::Bool => "bool",
            Self::Void => "void",
            Self::Struct(_) => "struct",
            Self::Array(_) => "array",
            Self::Slice(_) => "[]i32",
            Self::File => "File",
            Self::FileStream => "FileStream",
            Self::Buffer => "ByteBuffer",
            Self::BufferRef => "&ByteBuffer",
            Self::BufferMut => "&mut ByteBuffer",
        })
    }
}

impl Type {
    pub(crate) fn owned(self) -> bool {
        matches!(self, Self::File | Self::FileStream | Self::Buffer)
    }

    pub(crate) fn readable_buffer(self) -> bool {
        matches!(self, Self::Buffer | Self::BufferRef | Self::BufferMut)
    }

    pub(crate) fn borrowed_buffer(self) -> bool {
        matches!(self, Self::BufferRef | Self::BufferMut)
    }
    pub(crate) fn writable_buffer(self) -> bool {
        matches!(self, Self::Buffer | Self::BufferMut)
    }

    pub(crate) fn integer(self) -> bool {
        matches!(self, Self::I32 | Self::I64)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Resolution {
    Unused,
    Local(u32),
    Function(u32),
    Integer(i64),
    Field(u32),
    OpenFile { path: u32, write: bool },
    ReadFile(u32),
    OpenStream { path: u32, write: bool },
    StreamStatus(u32),
    ReadChunk { stream: u32, output: u32 },
    WriteChunk { stream: u32, input: u32 },
    WriteFile(u32),
    TryReadFile { path: u32, output: u32 },
    Sha256Parts { input: u32, output: u32 },
    Sha256Bytes { input: u32, output: u32 },
    TryCreateDirectory(u32),
    TryListDir { path: u32, output: u32 },
    TryCanonicalPath { path: u32, output: u32 },
    TryWriteFile { path: u32, input: u32 },
    TryReplaceFile { path: u32, input: u32 },
    PrintLine(u32),
    PrintBytes(u32),
    AppendLiteral { output: u32, literal: u32 },
    ArgumentCount,
    MoveOwner(u32),
    NewBuffer,
    Argument,
    CanonicalPath(u32),
    RuntimePath { buffer: u32, write: bool },
    PushByte(u32),
    PushWord(u32),
    SetWord(u32),
    Truncate(u32),
    ByteOrEof(u32),
    BufferByte(u32),
    BufferLen(u32),
    SimdMake,
    SimdLane,
    SimdBinary(SimdOp),
    Index { base: u32, length: u32 },
}

#[derive(Clone, Copy, Debug)]
pub(crate) struct Info {
    pub ty: Type,
    pub resolution: Resolution,
}

#[derive(Debug)]
pub struct Function {
    pub(crate) body: Option<NodeId>,
    pub(crate) abi: Abi,
    is_unsafe: bool,
    pub name: String,
    pub params: Vec<Type>,
    pub result: Type,
    pub(crate) locals: Vec<Type>,
    first_node: u32,
    info: Vec<Info>,
    pub(crate) drops: HashMap<NodeId, Vec<u32>>,
}

impl Function {
    pub(crate) fn info(&self, node: NodeId) -> Info {
        self.info[(node.0 - self.first_node) as usize]
    }
}

#[derive(Debug)]
pub(crate) struct StructDef {
    name: String,
    pub fields: Vec<(String, Type)>,
}

struct TypeTable<'a> {
    names: HashMap<(FileId, &'a str), u32>,
    structs: Vec<StructDef>,
}

impl TypeTable<'_> {
    fn read(&self, source: &Source, span: Span) -> Result<Type, Diagnostic> {
        let spelling = source.slice(span).unwrap();
        self.names
            .get(&(span.file, spelling))
            .copied()
            .map(Type::Struct)
            .map_or_else(|| read_type(source, span), Ok)
    }

    fn value(&self, source: &Source, span: Span) -> Result<Type, Diagnostic> {
        let ty = self.read(source, span)?;
        if ty == Type::Void {
            return Err(Diagnostic::new(
                span,
                "void is only allowed as a return type",
            ));
        }
        Ok(ty)
    }
}

#[derive(Debug)]
pub struct Checked {
    pub(crate) tree: Tree,
    pub functions: Vec<Function>,
    pub(crate) entry: Option<u32>,
    pub(crate) structs: Vec<StructDef>,
    pub(crate) literals: Vec<String>,
}

pub fn check(source: &Source) -> Result<Checked, Vec<Diagnostic>> {
    let tree = parse(source)?;
    if let Some(import) = tree.imports.first() {
        return Err(vec![Diagnostic::new(
            import.path,
            "file imports require project checking",
        )]);
    }
    analyze(source.id, |_| source, tree, &[]).map_err(|error| vec![error])
}

pub(crate) struct LinkedImport {
    pub from: FileId,
    pub target: ImportTarget,
    pub names: Vec<Span>,
}

pub(crate) enum ImportTarget {
    Source(FileId),
    Filesystem,
    Bytes,
    Io,
    Simd,
}

#[derive(Clone, Copy)]
enum Builtin {
    CanonicalPath,
    OpenRead,
    OpenStream(bool),
    StreamStatus,
    ReadChunk,
    WriteChunk,
    OpenWrite,
    ReadByte,
    WriteByte,
    Sha256Parts,
    Sha256Bytes,
    TryCreateDirectory,
    TryListDir,
    TryCanonicalPath,
    TryReadFile,
    TryWriteFile,
    TryReplaceFile,
    NewBuffer,
    Argument,
    ArgumentCount,
    PrintLine,
    PrintBytes,
    AppendLiteral,
    PushByte,
    PushWord,
    SetWord,
    Truncate,
    ByteOrEof,
    BufferByte,
    BufferLen,
    SimdMake,
    SimdLane,
    SimdBinary(SimdOp),
}

impl Builtin {
    fn named(module: &ImportTarget, name: &str) -> Option<Self> {
        match (module, name) {
            (ImportTarget::Simd, "i32x4") => Some(Self::SimdMake),
            (ImportTarget::Simd, "lane") => Some(Self::SimdLane),
            (ImportTarget::Simd, "addWrap") => Some(Self::SimdBinary(SimdOp::Add)),
            (ImportTarget::Simd, "bitAnd") => Some(Self::SimdBinary(SimdOp::And)),
            (ImportTarget::Simd, "bitOr") => Some(Self::SimdBinary(SimdOp::Or)),
            (ImportTarget::Simd, "bitXor") => Some(Self::SimdBinary(SimdOp::Xor)),
            (ImportTarget::Filesystem, "canonicalPath") => Some(Self::CanonicalPath),
            (ImportTarget::Filesystem, "tryOpenRead") => Some(Self::OpenStream(false)),
            (ImportTarget::Filesystem, "tryOpenWrite") => Some(Self::OpenStream(true)),
            (ImportTarget::Filesystem, "streamStatus") => Some(Self::StreamStatus),
            (ImportTarget::Filesystem, "tryReadChunk") => Some(Self::ReadChunk),
            (ImportTarget::Filesystem, "tryWriteChunk") => Some(Self::WriteChunk),
            (ImportTarget::Filesystem, "openRead") => Some(Self::OpenRead),
            (ImportTarget::Filesystem, "openWrite") => Some(Self::OpenWrite),
            (ImportTarget::Filesystem, "readByte") => Some(Self::ReadByte),
            (ImportTarget::Filesystem, "writeByte") => Some(Self::WriteByte),
            (ImportTarget::Filesystem, "tryMakeDir") => Some(Self::TryCreateDirectory),
            (ImportTarget::Filesystem, "tryListDir") => Some(Self::TryListDir),
            (ImportTarget::Filesystem, "tryCanonicalPath") => Some(Self::TryCanonicalPath),
            (ImportTarget::Filesystem, "tryReadFile") => Some(Self::TryReadFile),
            (ImportTarget::Filesystem, "tryReplaceFile") => Some(Self::TryReplaceFile),
            (ImportTarget::Filesystem, "tryWriteFile") => Some(Self::TryWriteFile),
            (ImportTarget::Io, "println") => Some(Self::PrintLine),
            (ImportTarget::Io, "printBytes") => Some(Self::PrintBytes),
            (ImportTarget::Bytes, "appendLiteral") => Some(Self::AppendLiteral),
            (ImportTarget::Bytes, "sha256Parts") => Some(Self::Sha256Parts),
            (ImportTarget::Bytes, "sha256Bytes") => Some(Self::Sha256Bytes),
            (ImportTarget::Bytes, "argCount") => Some(Self::ArgumentCount),
            (ImportTarget::Bytes, "argBytes") => Some(Self::Argument),
            (ImportTarget::Bytes, "newBuffer") => Some(Self::NewBuffer),
            (ImportTarget::Bytes, "setI32LE") => Some(Self::SetWord),
            (ImportTarget::Bytes, "truncateBytes") => Some(Self::Truncate),
            (ImportTarget::Bytes, "pushI32LE") => Some(Self::PushWord),
            (ImportTarget::Bytes, "byteOrEof") => Some(Self::ByteOrEof),
            (ImportTarget::Bytes, "pushByte") => Some(Self::PushByte),
            (ImportTarget::Bytes, "byteAt") => Some(Self::BufferByte),
            (ImportTarget::Bytes, "byteLength") => Some(Self::BufferLen),
            _ => None,
        }
    }
}

enum Declaration<'s> {
    Concrete(u32),
    Generic(Generic<'s>),
}

struct Generic<'s> {
    name: &'s str,
    parameter: &'s str,
    node: NodeId,
    body: Option<NodeId>,
    is_unsafe: bool,
    params: Vec<Option<Type>>,
    result: Option<Type>,
}

type Substitution<'s> = Option<(&'s str, Type)>;

#[derive(Default)]
struct Specializations<'s> {
    functions: Vec<Function>,
    plans: Vec<(NodeId, Substitution<'s>)>,
    cache: HashMap<(u32, Type), u32>,
}

impl<'s> Specializations<'s> {
    fn push(&mut self, function: Function, node: NodeId, substitution: Substitution<'s>) -> u32 {
        let index = self.functions.len() as u32;
        self.functions.push(function);
        self.plans.push((node, substitution));
        index
    }
}

fn substitute(source: &Source, span: Span, value: Substitution<'_>) -> Option<Type> {
    value
        .filter(|(name, _)| source.slice(span) == Some(*name))
        .map(|(_, ty)| ty)
}

pub(crate) fn analyze<'s>(
    root: FileId,
    source_for: impl Fn(FileId) -> &'s Source,
    tree: Tree,
    imports: &[LinkedImport],
) -> Result<Checked, Diagnostic> {
    let mut types = TypeTable {
        names: HashMap::new(),
        structs: Vec::new(),
    };
    let mut exported_types = HashMap::new();
    for &id in &tree.structs {
        let NodeKind::Struct {
            name,
            fields,
            exported,
            ..
        } = &tree.node(id).kind
        else {
            unreachable!()
        };
        let source = source_for(name.file);
        let spelling = source.slice(*name).unwrap();
        if read_type(source, *name).is_ok()
            || types
                .names
                .insert((name.file, spelling), types.structs.len() as u32)
                .is_some()
        {
            return Err(Diagnostic::new(
                *name,
                format!("duplicate type name '{spelling}'"),
            ));
        }
        if !(1..=64).contains(&fields.len()) {
            return Err(Diagnostic::new(
                *name,
                "struct requires one to 64 scalar fields",
            ));
        }
        let mut layout = Vec::<(String, Type)>::new();
        for &field in tree.children(fields) {
            let NodeKind::Parameter { name, ty, .. } = tree.node(field).kind else {
                unreachable!()
            };
            let field_name = source.slice(name).unwrap();
            if layout.iter().any(|(name, _)| name == field_name) {
                return Err(Diagnostic::new(
                    name,
                    format!("duplicate struct field '{field_name}'"),
                ));
            }
            let field_type = read_type(source, ty)
                .ok()
                .filter(|field| matches!(field, Type::I32 | Type::I64 | Type::Bool))
                .ok_or_else(|| Diagnostic::new(ty, "struct field must be i32, i64, or bool"))?;
            layout.push((field_name.into(), field_type));
        }
        if *exported {
            exported_types.insert((name.file, spelling), types.structs.len() as u32);
        }
        types.structs.push(StructDef {
            name: spelling.into(),
            fields: layout,
        });
    }

    for import in imports {
        if let ImportTarget::Source(target) = import.target {
            let source = source_for(import.from);
            for &name in &import.names {
                let spelling = source.slice(name).unwrap();
                if let Some(&index) = exported_types.get(&(target, spelling))
                    && types.names.insert((import.from, spelling), index).is_some()
                {
                    return Err(Diagnostic::new(
                        name,
                        format!("duplicate type binding '{spelling}'"),
                    ));
                }
            }
        }
    }

    let mut names = HashMap::<FileId, HashMap<&str, u32>>::new();
    let mut exports = HashMap::new();
    let mut c_symbols = HashMap::<&str, (usize, bool)>::new();
    let mut declarations = Vec::new();
    let mut specializations = Specializations::default();
    for &id in tree.functions() {
        let NodeKind::Function {
            name,
            params,
            result,
            body,
            abi,
            is_unsafe,
            exported,
            ..
        } = &tree.node(id).kind
        else {
            unreachable!()
        };
        let source = source_for(name.file);
        let spelling = source.slice(*name).unwrap();
        let declaration = declarations.len() as u32;
        let index = specializations.functions.len();
        if names
            .entry(name.file)
            .or_default()
            .insert(spelling, declaration)
            .is_some()
        {
            return Err(Diagnostic::new(
                *name,
                format!("duplicate function '{spelling}'"),
            ));
        }
        if *exported {
            exports.insert((name.file, spelling), declaration);
        }
        if let Some(&parameter) = tree.generic_parameters.get(&id) {
            let parameter_name = source.slice(parameter).unwrap();
            if *abi != Abi::Doom || (name.file == root && spelling == "main") {
                return Err(Diagnostic::new(
                    parameter,
                    "generic functions require the DOOM ABI and cannot be the entry point",
                ));
            }
            if types.read(source, parameter).is_ok() || parameter_name == "ByteBuffer" {
                return Err(Diagnostic::new(
                    parameter,
                    "type parameter shadows an existing type",
                ));
            }
            let params = tree
                .children(params)
                .iter()
                .map(|&param| {
                    let NodeKind::Parameter { ty, borrowed, .. } = tree.node(param).kind else {
                        unreachable!()
                    };
                    if borrowed {
                        return Err(Diagnostic::new(
                            ty,
                            "generic functions require copyable parameters",
                        ));
                    }
                    if source.slice(ty) == Some(parameter_name) {
                        Ok(None)
                    } else {
                        types.value(source, ty).map(Some)
                    }
                })
                .collect::<Result<Vec<_>, _>>()?;
            let result = if source.slice(*result) == Some(parameter_name) {
                None
            } else {
                Some(types.read(source, *result)?)
            };
            declarations.push(Declaration::Generic(Generic {
                name: spelling,
                parameter: parameter_name,
                node: id,
                body: *body,
                is_unsafe: *is_unsafe,
                params,
                result,
            }));
            continue;
        }
        let params = tree
            .children(params)
            .iter()
            .map(|&id| {
                let NodeKind::Parameter {
                    ty,
                    borrowed,
                    exclusive,
                    ..
                } = tree.node(id).kind
                else {
                    unreachable!()
                };
                if borrowed {
                    if *abi == Abi::Doom && source.slice(ty) == Some("ByteBuffer") {
                        return Ok(if exclusive {
                            Type::BufferMut
                        } else {
                            Type::BufferRef
                        });
                    }
                    return Err(Diagnostic::new(
                        ty,
                        "only DOOM parameters borrowing ByteBuffer are supported",
                    ));
                }
                check_abi_type(*abi, types.value(source, ty)?, ty)
            })
            .collect::<Result<Vec<_>, _>>()?;
        let result_span = *result;
        let result = check_abi_type(*abi, types.read(source, result_span)?, result_span)?;
        if *abi != Abi::Doom {
            if crate::c_abi::reserved_name(spelling) {
                return Err(Diagnostic::new(
                    *name,
                    format!("'{spelling}' is reserved in C"),
                ));
            }
            if spelling == "main" && (*abi == Abi::CImport || name.file != root) {
                return Err(Diagnostic::new(
                    *name,
                    "C symbol 'main' is reserved for the root entry point",
                ));
            }
            if spelling == "main" && (!params.is_empty() || result != Type::I32) {
                return Err(Diagnostic::new(
                    *name,
                    "C entry function must have signature main(): i32",
                ));
            }
            let definition = *abi == Abi::CExport;
            let (first, defined) = c_symbols.entry(spelling).or_insert((index, false));
            if (*defined && definition)
                || (*first != index
                    && (specializations.functions[*first].params != params
                        || specializations.functions[*first].result != result))
            {
                return Err(Diagnostic::new(
                    *name,
                    format!("conflicting C symbol '{spelling}'"),
                ));
            }
            *defined |= definition;
        }
        let concrete = specializations.push(
            Function {
                body: *body,
                abi: *abi,
                is_unsafe: *is_unsafe,
                name: spelling.into(),
                params,
                result,
                locals: Vec::new(),
                first_node: 0,
                info: Vec::new(),
                drops: HashMap::new(),
            },
            id,
            None,
        );
        declarations.push(Declaration::Concrete(concrete));
    }

    let entry = names
        .get(&root)
        .and_then(|scope| scope.get("main"))
        .map(|&id| match declarations[id as usize] {
            Declaration::Concrete(index) => index,
            Declaration::Generic(_) => unreachable!(),
        });
    let mut filesystem = HashMap::<FileId, HashMap<&str, Builtin>>::new();
    for import in imports {
        let source = source_for(import.from);
        let scope = names.entry(import.from).or_default();
        let std = filesystem.entry(import.from).or_default();
        for &name in &import.names {
            let spelling = source.slice(name).unwrap();
            if scope.contains_key(spelling) || std.contains_key(spelling) {
                return Err(Diagnostic::new(
                    name,
                    format!("duplicate module binding '{spelling}'"),
                ));
            }
            let missing = || Diagnostic::new(name, format!("module does not export '{spelling}'"));
            match import.target {
                ImportTarget::Source(target) => {
                    if let Some(&index) = exports.get(&(target, spelling)) {
                        scope.insert(spelling, index);
                    } else if !exported_types.contains_key(&(target, spelling)) {
                        return Err(missing());
                    }
                }
                ImportTarget::Filesystem
                | ImportTarget::Bytes
                | ImportTarget::Io
                | ImportTarget::Simd => {
                    let builtin = Builtin::named(&import.target, spelling).ok_or_else(missing)?;
                    std.insert(spelling, builtin);
                }
            }
        }
    }

    let mut literals = Vec::new();
    let mut index = 0;
    while let Some(&(id, substitution)) = specializations.plans.get(index) {
        let NodeKind::Function {
            first_node,
            params,
            body,
            ..
        } = &tree.node(id).kind
        else {
            unreachable!()
        };
        let first_node = *first_node;
        let mut info = vec![
            Info {
                ty: Type::Void,
                resolution: Resolution::Unused
            };
            (id.0 - first_node) as usize
        ];
        let mut drops = HashMap::new();
        let file = tree.node(id).span.file;
        let source = source_for(file);
        let function = &specializations.functions[index];
        let parameter_types = function.params.clone();
        let result = function.result;
        let is_unsafe = function.is_unsafe;
        let mut checker = Checker {
            source,
            types: &types,
            builtins: filesystem.get(&file),
            literals: &mut literals,
            drops: &mut drops,
            owned: vec![Vec::new()],
            moved: HashSet::new(),
            loop_scopes: Vec::new(),
            tree: &tree,
            first_node,
            info: &mut info,
            names: &names[&file],
            declarations: &declarations,
            specializations: &mut specializations,
            substitution,
            scopes: vec![HashMap::new()],
            locals: Vec::new(),
            result,
            is_unsafe,
        };
        for (&param, &ty) in tree.children(params).iter().zip(&parameter_types) {
            let NodeKind::Parameter { name, .. } = tree.node(param).kind else {
                unreachable!()
            };
            checker.bind(name, ty, false)?;
        }
        if let Some(body) = body
            && !checker.block(*body)?
            && checker.result != Type::Void
        {
            return Err(Diagnostic::new(
                tree.node(*body).span,
                "function can reach its end without returning a value",
            ));
        }
        let locals = checker.locals;
        let function = &mut specializations.functions[index];
        function.locals = locals;
        function.first_node = first_node;
        function.info = info;
        function.drops = drops;
        index += 1;
    }
    Ok(Checked {
        tree,
        functions: specializations.functions,
        entry,
        structs: types.structs,
        literals,
    })
}

fn check_abi_type(abi: Abi, ty: Type, span: Span) -> Result<Type, Diagnostic> {
    if abi != Abi::Doom && !matches!(ty, Type::I32 | Type::I64 | Type::Void) {
        return Err(Diagnostic::new(
            span,
            "C ABI supports i32, c_int, i64 and void returns",
        ));
    }
    Ok(ty)
}

fn read_type(source: &Source, span: Span) -> Result<Type, Diagnostic> {
    match source.slice(span).unwrap() {
        "i32" | "c_int" => Ok(Type::I32),
        "i64" => Ok(Type::I64),
        "i32x4" => Ok(Type::I32x4),
        "bool" => Ok(Type::Bool),
        "void" => Ok(Type::Void),
        name => Err(Diagnostic::new(
            span,
            format!("unknown or unsupported type '{name}'"),
        )),
    }
}

fn value_type(source: &Source, span: Span) -> Result<Type, Diagnostic> {
    let ty = read_type(source, span)?;
    if ty == Type::Void {
        return Err(Diagnostic::new(
            span,
            "void is only allowed as a return type",
        ));
    }
    Ok(ty)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Sources;
    use std::path::Path;

    fn check_text(text: &str) -> Result<Checked, Vec<Diagnostic>> {
        check(
            Sources::default()
                .add(Path::new("types.dm"), text.into())
                .unwrap(),
        )
    }

    #[test]
    fn checks_fibonacci_and_contextual_signed_minimum() {
        check_text(include_str!("../../../examples/fibonacci.dm")).unwrap();
        check_text("function f(): i64 { return -9223372036854775808; }").unwrap();
        check_text("function f(x: i64): i64 { return (1 + 2) * x; }").unwrap();
    }

    #[test]
    fn checks_scopes_assignments_and_forward_calls() {
        check_text("function f(): i32 { let x = 1; { const x = g(); } return x = 2; } function g(): i32 { return 3; }").unwrap();
    }

    #[test]
    fn rejects_invalid_names_types_and_literals() {
        for (text, message) in [
            ("function f(): i32 { return missing; }", "unknown local"),
            (
                "function f(): i32 { const x = 1; x = 2; return x; }",
                "immutable",
            ),
            ("function f(): i32 { return 2147483648; }", "out of range"),
            (
                "function f(): i32 { if (true) { return 1; } }",
                "reach its end",
            ),
            (
                "function f(): i32 { if (1) { return 1; } return 0; }",
                "expected bool",
            ),
            ("function f(x: i32): i64 { return x; }", "expected i64"),
            (
                "function f(x: i32): i32 { return f(); }",
                "expected 1 arguments",
            ),
            ("function f(): void { let x = f(); }", "requires a value"),
            ("function f(x: i32, x: i32): void {}", "duplicate binding"),
            (
                "function f(): void {} function f(): void {}",
                "duplicate function",
            ),
        ] {
            let errors = check_text(text).unwrap_err();
            assert!(errors[0].message.contains(message), "{errors:?}");
        }
    }
}
