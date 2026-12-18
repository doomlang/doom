use std::collections::HashMap;

use crate::{
    lexer::Kind::{self, *},
    parser::parse,
    source::{Diagnostic, FileId, Source, Span},
    syntax::{Abi, NodeId, NodeKind, Tree},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Type {
    I32,
    I64,
    Bool,
    Void,
}

impl std::fmt::Display for Type {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(match self {
            Self::I32 => "i32",
            Self::I64 => "i64",
            Self::Bool => "bool",
            Self::Void => "void",
        })
    }
}

impl Type {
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
pub struct Checked {
    pub(crate) tree: Tree,
    pub(crate) info: Vec<Info>,
    pub functions: Vec<Function>,
    pub(crate) entry: Option<u32>,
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
    pub target: FileId,
    pub names: Vec<Span>,
}

pub(crate) fn analyze<'s>(
    root: FileId,
    source_for: impl Fn(FileId) -> &'s Source,
    tree: Tree,
    imports: &[LinkedImport],
) -> Result<Checked, Diagnostic> {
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
                let NodeKind::Parameter { ty, .. } = tree.node(id).kind else {
                    unreachable!()
                };
                check_abi_type(*abi, value_type(source, ty)?, ty)
            })
            .collect::<Result<Vec<_>, _>>()?;
        let result = check_abi_type(*abi, read_type(source, *result)?, *result)?;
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
    for import in imports {
        let source = source_for(import.from);
        let scope = names.entry(import.from).or_default();
        for &name in &import.names {
            let spelling = source.slice(name).unwrap();
            let index = exports.get(&(import.target, spelling)).ok_or_else(|| {
                Diagnostic::new(name, format!("module does not export '{spelling}'"))
            })?;
            if scope.insert(spelling, *index).is_some() {
                return Err(Diagnostic::new(
                    name,
                    format!("duplicate module binding '{spelling}'"),
                ));
            }
        }
    }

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
    })
}

fn check_abi_type(abi: Abi, ty: Type, span: Span) -> Result<Type, Diagnostic> {
    if abi != Abi::Doom && ty == Type::Bool {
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
        self.locals.push(ty);
        scope.insert(name, local);
        Ok(local)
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
        self.lookup(name)
            .ok_or_else(|| self.error(id, format!("unknown local '{name}'")))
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
        Ok(returns)
    }

    fn statement(&mut self, id: NodeId) -> Result<bool, Diagnostic> {
        match &self.tree.node(id).kind {
            NodeKind::Block(_) => {
                self.scopes.push(HashMap::new());
                let returns = self.block(id)?;
                self.scopes.pop();
                return Ok(returns);
            }
            NodeKind::Binding {
                name,
                ty,
                init,
                mutable,
            } => {
                let expected = ty.map(|span| value_type(self.source, span)).transpose()?;
                let ty = self.expression(*init, expected)?;
                if ty == Type::Void {
                    return Err(self.error(*init, "binding requires a value"));
                }
                let local = self.bind(*name, ty, *mutable)?;
                self.record(id, ty, Resolution::Local(local.slot));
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
                self.statement(*body)?;
            }
            NodeKind::Expression(expr) => {
                self.expression(*expr, None)?;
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
            NodeKind::Cast(_, span) => read_type(self.source, span).ok(),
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
            NodeKind::Name => {
                let local = self.local(id)?;
                (local.ty, Resolution::Local(local.slot))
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
            NodeKind::Unary(Bang, child) => {
                self.expression(*child, Some(Type::Bool))?;
                (Type::Bool, Resolution::Unused)
            }
            NodeKind::Binary(Equal, lhs, rhs) => {
                let local = self.local(*lhs)?;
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
            NodeKind::Cast(child, target) => {
                let ty = read_type(self.source, *target)?;
                let from = self.expression(*child, None)?;
                if !from.integer() || !ty.integer() {
                    return Err(self.error(id, "only signed integer casts are supported"));
                }
                (ty, Resolution::Unused)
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
                for (&arg, &param) in args.iter().zip(&function.params) {
                    self.expression(arg, Some(param))?;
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
    fn rejects_invalid_names_types_and_paths() {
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
