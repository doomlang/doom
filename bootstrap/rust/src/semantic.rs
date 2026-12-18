use std::collections::{HashMap, HashSet};

use crate::{
    lexer::Kind::{self, *},
    parser::parse,
    source::{Diagnostic, FileId, Source, Span},
    syntax::{Abi, BindingType, NodeId, NodeKind, Tree},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Type {
    I32,
    I64,
    Bool,
    Void,
    Struct(u32),
    Array(u32),
    Slice(u32),
    File,
    Buffer,
    BufferRef,
    BufferMut,
}

impl std::fmt::Display for Type {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(match self {
            Self::I32 => "i32",
            Self::I64 => "i64",
            Self::Bool => "bool",
            Self::Void => "void",
            Self::Struct(_) => "struct",
            Self::Array(_) => "array",
            Self::Slice(_) => "[]i32",
            Self::File => "File",
            Self::Buffer => "ByteBuffer",
            Self::BufferRef => "&ByteBuffer",
            Self::BufferMut => "&mut ByteBuffer",
        })
    }
}

impl Type {
    pub(crate) fn owned(self) -> bool {
        matches!(self, Self::File | Self::Buffer)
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
    WriteFile(u32),
    PrintLine(u32),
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
    pub(crate) info: Vec<Info>,
    pub functions: Vec<Function>,
    pub(crate) entry: Option<u32>,
    pub(crate) structs: Vec<StructDef>,
    pub(crate) literals: Vec<String>,
    pub(crate) drops: HashMap<NodeId, Vec<u32>>,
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
}

#[derive(Clone, Copy)]
enum Builtin {
    CanonicalPath,
    OpenRead,
    OpenWrite,
    ReadByte,
    WriteByte,
    NewBuffer,
    Argument,
    ArgumentCount,
    PrintLine,
    PushByte,
    PushWord,
    SetWord,
    Truncate,
    ByteOrEof,
    BufferByte,
    BufferLen,
}

impl Builtin {
    fn named(module: &ImportTarget, name: &str) -> Option<Self> {
        match (module, name) {
            (ImportTarget::Filesystem, "canonicalPath") => Some(Self::CanonicalPath),
            (ImportTarget::Filesystem, "openRead") => Some(Self::OpenRead),
            (ImportTarget::Filesystem, "openWrite") => Some(Self::OpenWrite),
            (ImportTarget::Filesystem, "readByte") => Some(Self::ReadByte),
            (ImportTarget::Filesystem, "writeByte") => Some(Self::WriteByte),
            (ImportTarget::Io, "println") => Some(Self::PrintLine),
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
            let field_type = value_type(source, ty)
                .map_err(|_| Diagnostic::new(ty, "struct field must be i32, i64, or bool"))?;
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
    let mut functions: Vec<Function> = Vec::new();
    for &id in tree.functions() {
        let NodeKind::Function {
            name,
            params,
            result,
            body,
            abi,
            is_unsafe,
            exported,
        } = &tree.node(id).kind
        else {
            unreachable!()
        };
        let source = source_for(name.file);
        let spelling = source.slice(*name).unwrap();
        let index = functions.len();
        if names
            .entry(name.file)
            .or_default()
            .insert(spelling, index as u32)
            .is_some()
        {
            return Err(Diagnostic::new(
                *name,
                format!("duplicate function '{spelling}'"),
            ));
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
                    && (functions[*first].params != params || functions[*first].result != result))
            {
                return Err(Diagnostic::new(
                    *name,
                    format!("conflicting C symbol '{spelling}'"),
                ));
            }
            *defined |= definition;
        }
        if *exported {
            exports.insert((name.file, spelling), index as u32);
        }
        functions.push(Function {
            body: *body,
            abi: *abi,
            is_unsafe: *is_unsafe,
            name: spelling.into(),
            params,
            result,
            locals: Vec::new(),
        });
    }

    let entry = names
        .get(&root)
        .and_then(|scope| scope.get("main"))
        .copied();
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
                ImportTarget::Filesystem | ImportTarget::Bytes | ImportTarget::Io => {
                    let builtin = Builtin::named(&import.target, spelling).ok_or_else(missing)?;
                    std.insert(spelling, builtin);
                }
            }
        }
    }

    let mut literals = Vec::new();
    let mut drops = HashMap::new();
    let mut info = vec![
        Info {
            ty: Type::Void,
            resolution: Resolution::Unused
        };
        tree.nodes.len()
    ];
    for (index, &id) in tree.functions().iter().enumerate() {
        let NodeKind::Function { params, body, .. } = &tree.node(id).kind else {
            unreachable!()
        };
        let file = tree.node(id).span.file;
        let source = source_for(file);
        let function = &functions[index];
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
            info: &mut info,
            names: &names[&file],
            functions: &functions,
            scopes: vec![HashMap::new()],
            locals: Vec::new(),
            result: function.result,
            is_unsafe: function.is_unsafe,
        };
        for (&param, &ty) in tree.children(params).iter().zip(&function.params) {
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
        functions[index].locals = checker.locals;
    }
    Ok(Checked {
        tree,
        info,
        functions,
        entry,
        structs: types.structs,
        literals,
        drops,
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

#[derive(Clone, Copy)]
struct Local {
    slot: u32,
    ty: Type,
    mutable: bool,
}

struct Checker<'a> {
    source: &'a Source,
    types: &'a TypeTable<'a>,
    builtins: Option<&'a HashMap<&'a str, Builtin>>,
    literals: &'a mut Vec<String>,
    drops: &'a mut HashMap<NodeId, Vec<u32>>,
    owned: Vec<Vec<u32>>,
    moved: HashSet<u32>,
    loop_scopes: Vec<usize>,
    tree: &'a Tree,
    info: &'a mut [Info],
    names: &'a HashMap<&'a str, u32>,
    functions: &'a [Function],
    scopes: Vec<HashMap<&'a str, Local>>,
    locals: Vec<Type>,
    result: Type,
    is_unsafe: bool,
}

impl Checker<'_> {
    fn bind(&mut self, span: Span, ty: Type, mutable: bool) -> Result<Local, Diagnostic> {
        let name = self.source.slice(span).unwrap();
        let scope = self.scopes.last_mut().unwrap();
        if scope.contains_key(name) {
            return Err(Diagnostic::new(span, format!("duplicate binding '{name}'")));
        }
        let local = Local {
            slot: self.locals.len() as u32,
            ty,
            mutable,
        };
        if let Type::Struct(index) = ty {
            self.locals.extend(
                self.types.structs[index as usize]
                    .fields
                    .iter()
                    .map(|(_, ty)| *ty),
            );
        } else if let Type::Array(length) = ty {
            self.locals
                .extend(std::iter::repeat_n(Type::I32, length as usize));
        } else {
            self.locals.push(ty);
        }
        scope.insert(name, local);
        if ty.owned() {
            self.owned.last_mut().unwrap().push(local.slot);
        }
        Ok(local)
    }

    fn borrow_slice(&mut self, name: Span, init: NodeId) -> Result<Local, Diagnostic> {
        let owner = self.local(init)?;
        let (base, length) = self.sequence(init, owner)?;
        let spelling = self.source.slice(name).unwrap();
        let scope = self.scopes.last_mut().unwrap();
        if scope.contains_key(spelling) {
            return Err(Diagnostic::new(
                name,
                format!("duplicate binding '{spelling}'"),
            ));
        }
        let slice = Local {
            slot: base,
            ty: Type::Slice(length),
            mutable: false,
        };
        scope.insert(spelling, slice);
        Ok(slice)
    }

    fn sequence(&self, id: NodeId, local: Local) -> Result<(u32, u32), Diagnostic> {
        match local.ty {
            Type::Array(length) | Type::Slice(length) => Ok((local.slot, length)),
            _ => Err(self.error(id, "expected a local array or slice")),
        }
    }

    fn lookup(&self, name: &str) -> Option<Local> {
        self.scopes
            .iter()
            .rev()
            .find_map(|scope| scope.get(name).copied())
    }

    fn local(&self, id: NodeId) -> Result<Local, Diagnostic> {
        let node = self.tree.node(id);
        if !matches!(node.kind, NodeKind::Name) {
            return Err(self.error(id, "expected a local binding name"));
        }
        let name = self.source.slice(node.span).unwrap();
        let local = self
            .lookup(name)
            .ok_or_else(|| self.error(id, format!("unknown local '{name}'")))?;
        if self.moved.contains(&local.slot) {
            return Err(self.error(
                id,
                format!(
                    "use of moved {} '{name}'",
                    if local.ty == Type::File {
                        "file"
                    } else {
                        "buffer"
                    }
                ),
            ));
        }
        Ok(local)
    }

    fn error(&self, id: NodeId, message: impl Into<String>) -> Diagnostic {
        Diagnostic::new(self.tree.node(id).span, message)
    }

    fn record(&mut self, id: NodeId, ty: Type, resolution: Resolution) {
        self.info[id.0 as usize] = Info { ty, resolution };
    }

    fn block(&mut self, id: NodeId) -> Result<bool, Diagnostic> {
        let NodeKind::Block(children) = &self.tree.node(id).kind else {
            unreachable!()
        };
        let mut returns = false;
        for &statement in self.tree.children(children) {
            returns |= self.statement(statement)?;
        }
        if !returns {
            self.record_drops(id, self.owned.len() - 1);
        }
        Ok(returns)
    }

    fn record_drops(&mut self, id: NodeId, first_scope: usize) {
        let slots: Vec<_> = self.owned[first_scope..]
            .iter()
            .rev()
            .flat_map(|scope| scope.iter().rev().copied())
            .filter(|slot| !self.moved.contains(slot))
            .collect();
        if !slots.is_empty() {
            self.drops.insert(id, slots);
        }
    }

    fn statement(&mut self, id: NodeId) -> Result<bool, Diagnostic> {
        match &self.tree.node(id).kind {
            NodeKind::Block(_) => {
                self.scopes.push(HashMap::new());
                self.owned.push(Vec::new());
                let returns = self.block(id)?;
                self.scopes.pop();
                self.owned.pop();
                return Ok(returns);
            }
            NodeKind::Binding {
                name,
                ty,
                init,
                mutable,
            } => {
                if let Some(BindingType::Slice(element)) = ty {
                    if *mutable || value_type(self.source, *element)? != Type::I32 {
                        return Err(Diagnostic::new(
                            *name,
                            "slices must be const bindings of type []i32",
                        ));
                    }
                    let local = self.borrow_slice(*name, *init)?;
                    self.record(id, local.ty, Resolution::Local(local.slot));
                    return Ok(false);
                }
                let expected = match ty {
                    Some(BindingType::Named(span)) => Some(self.types.value(self.source, *span)?),
                    _ => None,
                };
                let moving = if matches!(self.tree.node(*init).kind, NodeKind::Name) {
                    let local = self.local(*init)?;
                    local.ty.owned().then_some(local)
                } else {
                    None
                };
                let ty = if let Some(owner) = moving {
                    let slot = owner.slot;
                    if !self.owned.last().unwrap().contains(&slot) {
                        return Err(self.error(
                            *init,
                            "resources may only move between bindings in the same block",
                        ));
                    }
                    if expected.is_some() {
                        return Err(self.error(*init, "owned bindings require inferred types"));
                    }
                    self.moved.insert(slot);
                    owner.ty
                } else if let NodeKind::Array(values) = &self.tree.node(*init).kind {
                    if *mutable || expected.is_some() || !(1..=1024).contains(&values.len()) {
                        return Err(self.error(*init, "array literals require an inferred const binding with 1 to 1024 i32 elements"));
                    }
                    for &value in self.tree.children(values) {
                        self.expression(value, Some(Type::I32))?;
                    }
                    Type::Array(values.len() as u32)
                } else {
                    self.expression(*init, expected)?
                };
                if ty == Type::Void {
                    return Err(self.error(*init, "binding requires a value"));
                }
                if ty.owned() && (*mutable || expected.is_some()) {
                    return Err(Diagnostic::new(
                        *name,
                        "owned resources require inferred const bindings",
                    ));
                }
                let local = self.bind(*name, ty, *mutable)?;
                self.record(id, ty, Resolution::Local(local.slot));
                if let Some(owner) = moving {
                    self.record(*init, owner.ty, Resolution::MoveOwner(owner.slot));
                }
            }
            NodeKind::Return(value) => {
                match (self.result, value) {
                    (Type::Void, None) => {}
                    (Type::Void, Some(_)) => {
                        return Err(self.error(id, "void function cannot return a value"));
                    }
                    (_, None) => return Err(self.error(id, "return requires a value")),
                    (ty, Some(value)) => {
                        self.expression(*value, Some(ty))?;
                    }
                }
                self.record_drops(id, 0);
                return Ok(true);
            }
            NodeKind::If { condition, yes, no } => {
                self.expression(*condition, Some(Type::Bool))?;
                let yes = self.statement(*yes)?;
                let no = no
                    .map(|node| self.statement(node))
                    .transpose()?
                    .unwrap_or(false);
                return Ok(yes && no);
            }
            NodeKind::While { condition, body } => {
                self.expression(*condition, Some(Type::Bool))?;
                self.loop_scopes.push(self.owned.len());
                self.statement(*body)?;
                self.loop_scopes.pop();
            }
            NodeKind::Break | NodeKind::Continue => {
                let Some(&first_scope) = self.loop_scopes.last() else {
                    return Err(self.error(id, "loop control requires an enclosing loop"));
                };
                self.record_drops(id, first_scope);
                return Ok(true);
            }
            NodeKind::Expression(expr) => {
                if self.expression(*expr, None)?.owned() {
                    return Err(self.error(*expr, "an owned resource must be bound to a const"));
                }
            }
            _ => unreachable!(),
        }
        Ok(false)
    }

    fn hint(&self, id: NodeId) -> Option<Type> {
        let node = self.tree.node(id);
        match node.kind {
            NodeKind::Name => self
                .lookup(self.source.slice(node.span)?)
                .map(|local| local.ty),
            NodeKind::Boolean(_) | NodeKind::Unary(Bang, _) => Some(Type::Bool),
            NodeKind::Unary(Minus, child) => self.hint(child),
            NodeKind::Cast(_, span) | NodeKind::Construct(span, _) => {
                self.types.read(self.source, span).ok()
            }
            NodeKind::Index(_, _) => Some(Type::I32),
            NodeKind::Member(base, name) => {
                let base = self.hint(base)?;
                if matches!(base, Type::Array(_) | Type::Slice(_))
                    && self.source.slice(name) == Some("length")
                {
                    Some(Type::I32)
                } else {
                    self.field(base, name).ok().map(|(_, ty)| ty)
                }
            }
            NodeKind::Binary(op, lhs, rhs) if arithmetic(op) => {
                self.hint(lhs).or_else(|| self.hint(rhs))
            }
            NodeKind::Binary(Equal, lhs, _) => self.hint(lhs),
            NodeKind::Binary(_, _, _) => Some(Type::Bool),
            NodeKind::Call(callee, _) => self
                .function_id(callee)
                .ok()
                .map(|id| self.functions[id as usize].result),
            _ => None,
        }
    }

    fn field(&self, base: Type, name: Span) -> Result<(u32, Type), Diagnostic> {
        let Type::Struct(index) = base else {
            return Err(Diagnostic::new(name, "field access requires a struct"));
        };
        let definition = &self.types.structs[index as usize];
        let field = self.source.slice(name).unwrap();
        definition
            .fields
            .iter()
            .enumerate()
            .find(|(_, (spelling, _))| spelling == field)
            .map(|(index, (_, ty))| (index as u32, *ty))
            .ok_or_else(|| {
                Diagnostic::new(
                    name,
                    format!("struct '{}' has no field '{field}'", definition.name),
                )
            })
    }

    fn builtin(&self, callee: NodeId) -> Option<Builtin> {
        let node = self.tree.node(callee);
        if !matches!(node.kind, NodeKind::Name) {
            return None;
        }
        let name = self.source.slice(node.span)?;
        if self.lookup(name).is_some() {
            return None;
        }
        self.builtins?.get(name).copied()
    }

    fn builtin_call(
        &mut self,
        id: NodeId,
        builtin: Builtin,
        args: &[NodeId],
    ) -> Result<(Type, Resolution), Diagnostic> {
        match (builtin, args) {
            (Builtin::OpenRead | Builtin::OpenWrite, [path]) => {
                let node = self.tree.node(*path);
                if !matches!(node.kind, NodeKind::StringLiteral) {
                    return Ok((
                        Type::File,
                        Resolution::RuntimePath {
                            buffer: self.buffer(*path)?,
                            write: matches!(builtin, Builtin::OpenWrite),
                        },
                    ));
                }
                let quoted = self.source.slice(node.span).unwrap();
                let path = &quoted[1..quoted.len() - 1];
                if path.is_empty() || path.len() > 4096 {
                    return Err(Diagnostic::new(
                        node.span,
                        "file path must contain 1 to 4096 bytes",
                    ));
                }
                let index = self.literals.len() as u32;
                self.literals.push(path.into());
                Ok((
                    Type::File,
                    Resolution::OpenFile {
                        path: index,
                        write: matches!(builtin, Builtin::OpenWrite),
                    },
                ))
            }
            (Builtin::ReadByte, [owner]) => {
                Ok((Type::I32, Resolution::ReadFile(self.file(*owner)?)))
            }
            (Builtin::WriteByte, [owner, value]) => {
                let slot = self.file(*owner)?;
                self.expression(*value, Some(Type::I32))?;
                Ok((Type::Void, Resolution::WriteFile(slot)))
            }
            (Builtin::CanonicalPath, [path]) => {
                Ok((Type::Buffer, Resolution::CanonicalPath(self.buffer(*path)?)))
            }
            (Builtin::ArgumentCount, []) => Ok((Type::I32, Resolution::ArgumentCount)),
            (Builtin::PrintLine, [literal]) => {
                let node = self.tree.node(*literal);
                if !matches!(node.kind, NodeKind::StringLiteral) {
                    return Err(self.error(*literal, "println expects a string literal"));
                }
                let quoted = self.source.slice(node.span).unwrap();
                let text = &quoted[1..quoted.len() - 1];
                if text.len() > 4096 {
                    return Err(self.error(*literal, "println literal exceeds 4096 bytes"));
                }
                let index = self.literals.len() as u32;
                self.literals.push(text.into());
                Ok((Type::Void, Resolution::PrintLine(index)))
            }
            (Builtin::Argument, [index]) => {
                self.expression(*index, Some(Type::I32))?;
                Ok((Type::Buffer, Resolution::Argument))
            }
            (Builtin::NewBuffer, []) => Ok((Type::Buffer, Resolution::NewBuffer)),
            (
                Builtin::PushByte | Builtin::PushWord | Builtin::BufferByte | Builtin::ByteOrEof,
                [owner, operand],
            ) => {
                let slot = self.buffer(*owner)?;
                self.expression(*operand, Some(Type::I32))?;
                if matches!(builtin, Builtin::PushByte | Builtin::PushWord) {
                    if !self.local(*owner)?.ty.writable_buffer() {
                        return Err(self.error(*owner, "cannot mutate a read-only buffer borrow"));
                    }
                    Ok((
                        Type::Void,
                        if matches!(builtin, Builtin::PushWord) {
                            Resolution::PushWord(slot)
                        } else {
                            Resolution::PushByte(slot)
                        },
                    ))
                } else {
                    Ok((
                        Type::I32,
                        if matches!(builtin, Builtin::ByteOrEof) {
                            Resolution::ByteOrEof(slot)
                        } else {
                            Resolution::BufferByte(slot)
                        },
                    ))
                }
            }
            (Builtin::SetWord, [owner, offset, value]) => {
                let slot = self.writable_buffer(*owner)?;
                self.expression(*offset, Some(Type::I32))?;
                self.expression(*value, Some(Type::I32))?;
                Ok((Type::Void, Resolution::SetWord(slot)))
            }
            (Builtin::Truncate, [owner, length]) => {
                let slot = self.writable_buffer(*owner)?;
                self.expression(*length, Some(Type::I32))?;
                Ok((Type::Void, Resolution::Truncate(slot)))
            }
            (Builtin::BufferLen, [owner]) => {
                Ok((Type::I32, Resolution::BufferLen(self.buffer(*owner)?)))
            }
            _ => Err(self.error(id, "wrong argument count for standard library function")),
        }
    }

    fn writable_buffer(&self, id: NodeId) -> Result<u32, Diagnostic> {
        let local = self.local(id)?;
        if !local.ty.writable_buffer() {
            return Err(self.error(id, "expected a writable byte buffer"));
        }
        Ok(local.slot)
    }

    fn buffer(&self, id: NodeId) -> Result<u32, Diagnostic> {
        let local = self.local(id)?;
        if !local.ty.readable_buffer() {
            return Err(self.error(id, "expected a byte buffer or read-only buffer parameter"));
        }
        Ok(local.slot)
    }

    fn file(&self, id: NodeId) -> Result<u32, Diagnostic> {
        let local = self.local(id)?;
        if local.ty != Type::File {
            return Err(self.error(id, "expected an owned file binding"));
        }
        Ok(local.slot)
    }

    fn function_id(&self, id: NodeId) -> Result<u32, Diagnostic> {
        let node = self.tree.node(id);
        if !matches!(node.kind, NodeKind::Name) {
            return Err(self.error(id, "expected a named function"));
        }
        let name = self.source.slice(node.span).unwrap();
        if self.lookup(name).is_some() {
            return Err(self.error(id, format!("local '{name}' is not callable")));
        }
        self.names
            .get(name)
            .copied()
            .ok_or_else(|| self.error(id, format!("unknown function '{name}'")))
    }

    fn literal(
        &self,
        id: NodeId,
        magnitude: u64,
        negative: bool,
        expected: Option<Type>,
    ) -> Result<(Type, Resolution), Diagnostic> {
        let ty = expected.filter(|ty| ty.integer()).unwrap_or(Type::I32);
        let value = if negative {
            -i128::from(magnitude)
        } else {
            i128::from(magnitude)
        };
        let fits = match ty {
            Type::I32 => i32::try_from(value).is_ok(),
            Type::I64 => i64::try_from(value).is_ok(),
            _ => unreachable!(),
        };
        if !fits {
            return Err(self.error(id, format!("integer literal is out of range for {ty}")));
        }
        Ok((ty, Resolution::Integer(value as i64)))
    }

    fn expression(&mut self, id: NodeId, expected: Option<Type>) -> Result<Type, Diagnostic> {
        let (ty, resolution) = match &self.tree.node(id).kind {
            NodeKind::Integer(value) => self.literal(id, *value, false, expected)?,
            NodeKind::Boolean(_) => (Type::Bool, Resolution::Unused),
            NodeKind::StringLiteral => {
                return Err(self.error(
                    id,
                    "string literals are only supported for file paths and println",
                ));
            }
            NodeKind::Name => {
                let local = self.local(id)?;
                if local.ty.owned() || local.ty.borrowed_buffer() {
                    return Err(self.error(
                        id,
                        "an owned resource can only move into a const binding or be used by its standard library operations",
                    ));
                }
                if matches!(local.ty, Type::Array(_) | Type::Slice(_)) {
                    return Err(self.error(id, "an array or slice can only be borrowed, indexed, or queried for its length"));
                }
                (local.ty, Resolution::Local(local.slot))
            }
            NodeKind::Array(_) => {
                return Err(self.error(id, "array literals require a local const binding"));
            }
            NodeKind::Index(base, index) => {
                let (base, length) = self.sequence(*base, self.local(*base)?)?;
                self.expression(*index, Some(Type::I32))?;
                (Type::I32, Resolution::Index { base, length })
            }
            NodeKind::Unary(Minus, child) => {
                if let NodeKind::Integer(value) = self.tree.node(*child).kind {
                    self.literal(id, value, true, expected)?
                } else {
                    let ty = self.expression(*child, expected.filter(|ty| ty.integer()))?;
                    if !ty.integer() {
                        return Err(self.error(id, "unary minus requires an integer"));
                    }
                    (ty, Resolution::Unused)
                }
            }
            NodeKind::Borrow { .. } => {
                return Err(self.error(id, "buffer borrows are only allowed as call arguments"));
            }
            NodeKind::Unary(Bang, child) => {
                self.expression(*child, Some(Type::Bool))?;
                (Type::Bool, Resolution::Unused)
            }
            NodeKind::Binary(Equal, lhs, rhs) => {
                let local = if let NodeKind::Member(base, name) = self.tree.node(*lhs).kind {
                    let mut local = self.local(base)?;
                    let (offset, ty) = self.field(local.ty, name)?;
                    local.slot += offset;
                    local.ty = ty;
                    local
                } else {
                    self.local(*lhs)?
                };
                if !local.mutable {
                    return Err(self.error(*lhs, "cannot assign to an immutable binding"));
                }
                self.expression(*rhs, Some(local.ty))?;
                (local.ty, Resolution::Local(local.slot))
            }
            NodeKind::Binary(op, lhs, rhs) => (
                self.binary(id, *op, *lhs, *rhs, expected)?,
                Resolution::Unused,
            ),
            NodeKind::Construct(name, fields) => {
                let ty = self.types.read(self.source, *name)?;
                let Type::Struct(index) = ty else {
                    return Err(self.error(id, "expected a struct type"));
                };
                let definition = &self.types.structs[index as usize];
                let mut seen = 0u64;
                for &field in self.tree.children(fields) {
                    let NodeKind::FieldInit { name, value } = self.tree.node(field).kind else {
                        unreachable!()
                    };
                    let (offset, field_ty) = self.field(ty, name)?;
                    let mask = 1u64 << offset;
                    if seen & mask != 0 {
                        return Err(self.error(field, "duplicate field initializer"));
                    }
                    seen |= mask;
                    self.expression(value, Some(field_ty))?;
                    self.record(field, field_ty, Resolution::Field(offset));
                }
                if let Some((_, (field, _))) = definition
                    .fields
                    .iter()
                    .enumerate()
                    .find(|(offset, _)| seen & (1u64 << offset) == 0)
                {
                    return Err(self.error(id, format!("missing initializer for field '{field}'")));
                }
                (ty, Resolution::Unused)
            }
            NodeKind::Member(base, name) => {
                if self.source.slice(*name) == Some("length")
                    && let Ok(local) = self.local(*base)
                    && let Ok((_, length)) = self.sequence(*base, local)
                {
                    (Type::I32, Resolution::Integer(i64::from(length)))
                } else {
                    let ty = self.expression(*base, None)?;
                    let (offset, field_ty) = self.field(ty, *name)?;
                    (field_ty, Resolution::Field(offset))
                }
            }
            NodeKind::Cast(child, target) => {
                let ty = self.types.read(self.source, *target)?;
                let from = self.expression(*child, None)?;
                if !from.integer() || !ty.integer() {
                    return Err(self.error(id, "only signed integer casts are supported"));
                }
                (ty, Resolution::Unused)
            }
            NodeKind::Call(callee, args) if self.builtin(*callee).is_some() => {
                let builtin = self.builtin(*callee).unwrap();
                self.builtin_call(id, builtin, self.tree.children(args))?
            }
            NodeKind::Call(callee, args) => {
                let index = self.function_id(*callee)?;
                let function = &self.functions[index as usize];
                if function.is_unsafe && !self.is_unsafe {
                    return Err(self.error(
                        id,
                        format!(
                            "call to unsafe function '{}' requires an unsafe function body",
                            function.name
                        ),
                    ));
                }
                let args = self.tree.children(args);
                if args.len() != function.params.len() {
                    return Err(self.error(
                        id,
                        format!(
                            "expected {} arguments, got {}",
                            function.params.len(),
                            args.len()
                        ),
                    ));
                }
                let mut borrows = HashMap::new();
                for (&arg, &param) in args.iter().zip(&function.params) {
                    if param.borrowed_buffer() {
                        let NodeKind::Borrow { target, exclusive } = self.tree.node(arg).kind
                        else {
                            return Err(self.error(arg, "read-only buffer arguments require & followed by a buffer name; exclusive arguments require &mut"));
                        };
                        if exclusive != (param == Type::BufferMut) {
                            return Err(self.error(
                                arg,
                                "buffer borrow does not match the parameter's mutability",
                            ));
                        }
                        let slot = self.buffer(target)?;
                        if exclusive && !self.local(target)?.ty.writable_buffer() {
                            return Err(
                                self.error(arg, "cannot exclusively borrow a read-only buffer")
                            );
                        }
                        if borrows
                            .insert(slot, exclusive)
                            .is_some_and(|previous| previous || exclusive)
                        {
                            return Err(self
                                .error(arg, "exclusive buffer argument aliases another argument"));
                        }
                        self.record(arg, param, Resolution::Local(slot));
                    } else {
                        self.expression(arg, Some(param))?;
                    }
                }
                (function.result, Resolution::Function(index))
            }
            _ => unreachable!(),
        };
        if let Some(expected) = expected.filter(|&expected| expected != ty) {
            return Err(self.error(id, format!("expected {expected}, found {ty}")));
        }
        self.record(id, ty, resolution);
        Ok(ty)
    }

    fn binary(
        &mut self,
        id: NodeId,
        op: Kind,
        lhs: NodeId,
        rhs: NodeId,
        expected: Option<Type>,
    ) -> Result<Type, Diagnostic> {
        if matches!(op, AndAnd | OrOr) {
            self.expression(lhs, Some(Type::Bool))?;
            self.expression(rhs, Some(Type::Bool))?;
            return Ok(Type::Bool);
        }
        let hint = self
            .hint(lhs)
            .or_else(|| self.hint(rhs))
            .or(expected.filter(|ty| arithmetic(op) && ty.integer()));
        let left = self.expression(lhs, hint.filter(|ty| ty.integer()))?;
        self.expression(rhs, Some(left))?;
        if !(left.integer() || matches!(op, EqualEqual | BangEqual) && left == Type::Bool) {
            return Err(self.error(id, "invalid operands for binary operator"));
        }
        Ok(if arithmetic(op) { left } else { Type::Bool })
    }
}

fn arithmetic(op: Kind) -> bool {
    matches!(op, Plus | Minus | Star | Slash | Percent)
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
