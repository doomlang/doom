use super::*;

mod builtins;

#[derive(Clone, Copy)]
pub(super) struct Local {
    slot: u32,
    ty: Type,
    mutable: bool,
}

pub(super) struct Checker<'a, 's> {
    pub(super) source: &'a Source,
    pub(super) types: &'a TypeTable<'a>,
    pub(super) builtins: Option<&'a HashMap<&'a str, Builtin>>,
    pub(super) literals: &'a mut Vec<String>,
    pub(super) drops: &'a mut HashMap<NodeId, Vec<u32>>,
    pub(super) owned: Vec<Vec<u32>>,
    pub(super) moved: HashSet<u32>,
    pub(super) loop_scopes: Vec<usize>,
    pub(super) tree: &'a Tree,
    pub(super) first_node: u32,
    pub(super) info: &'a mut [Info],
    pub(super) names: &'a HashMap<&'a str, u32>,
    pub(super) declarations: &'a [Declaration<'s>],
    pub(super) specializations: &'a mut Specializations<'s>,
    pub(super) substitution: Substitution<'s>,
    pub(super) scopes: Vec<HashMap<&'a str, Local>>,
    pub(super) locals: Vec<Type>,
    pub(super) result: Type,
    pub(super) is_unsafe: bool,
}

impl Checker<'_, '_> {
    pub(super) fn bind(
        &mut self,
        span: Span,
        ty: Type,
        mutable: bool,
    ) -> Result<Local, Diagnostic> {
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
        } else if ty == Type::I32x4 {
            self.locals.extend([Type::I32; 4]);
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
                    if matches!(local.ty, Type::File | Type::FileStream) {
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
        self.info[(id.0 - self.first_node) as usize] = Info { ty, resolution };
    }

    pub(super) fn block(&mut self, id: NodeId) -> Result<bool, Diagnostic> {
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
                    Some(BindingType::Named(span)) => Some(
                        if let Some(ty) = substitute(self.source, *span, self.substitution) {
                            ty
                        } else {
                            self.types.value(self.source, *span)?
                        },
                    ),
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
            NodeKind::Cast(_, span) | NodeKind::Construct(span, _) => self.read_type(span).ok(),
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
            NodeKind::Call(callee, _) => {
                let declaration = self.function_id(callee).ok()?;
                match &self.declarations[declaration as usize] {
                    Declaration::Concrete(index) => {
                        Some(self.specializations.functions[*index as usize].result)
                    }
                    Declaration::Generic(generic) => {
                        let argument = self.tree.type_arguments.get(&id)?;
                        generic.result.or_else(|| self.read_type(*argument).ok())
                    }
                }
            }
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

    fn stream(&self, id: NodeId) -> Result<u32, Diagnostic> {
        let local = self.local(id)?;
        if local.ty != Type::FileStream {
            return Err(self.error(id, "expected an owned file stream binding"));
        }
        Ok(local.slot)
    }

    fn read_type(&self, span: Span) -> Result<Type, Diagnostic> {
        substitute(self.source, span, self.substitution)
            .map_or_else(|| self.types.read(self.source, span), Ok)
    }

    fn resolve_call(&mut self, id: NodeId, declaration: u32) -> Result<u32, Diagnostic> {
        let argument = self.tree.type_arguments.get(&id).copied();
        match &self.declarations[declaration as usize] {
            Declaration::Concrete(index) if argument.is_none() => Ok(*index),
            Declaration::Concrete(_) => {
                Err(self.error(id, "function does not accept a type argument"))
            }
            Declaration::Generic(generic) => {
                let argument = argument.ok_or_else(|| {
                    self.error(id, "generic call requires an explicit type argument")
                })?;
                let ty = self.read_type(argument)?;
                if !matches!(ty, Type::I32 | Type::I64 | Type::Bool | Type::Struct(_)) {
                    return Err(Diagnostic::new(
                        argument,
                        "type argument must be a copyable scalar or struct",
                    ));
                }
                if let Some(&index) = self.specializations.cache.get(&(declaration, ty)) {
                    return Ok(index);
                }
                if self.specializations.cache.len() >= 1024 {
                    return Err(self.error(id, "generic specialization limit exceeded"));
                }
                let suffix = match ty {
                    Type::Struct(index) => format!("struct{index}"),
                    _ => ty.to_string(),
                };
                let params = generic
                    .params
                    .iter()
                    .map(|param| param.unwrap_or(ty))
                    .collect();
                let index = self.specializations.push(
                    Function {
                        body: generic.body,
                        abi: Abi::Doom,
                        is_unsafe: generic.is_unsafe,
                        name: format!("{}__{}", generic.name, suffix),
                        params,
                        result: generic.result.unwrap_or(ty),
                        locals: Vec::new(),
                        first_node: 0,
                        info: Vec::new(),
                        drops: HashMap::new(),
                    },
                    generic.node,
                    Some((generic.parameter, ty)),
                );
                self.specializations.cache.insert((declaration, ty), index);
                Ok(index)
            }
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
                let ty = self.read_type(*name)?;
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
                let ty = self.read_type(*target)?;
                let from = self.expression(*child, None)?;
                if !from.integer() || !ty.integer() {
                    return Err(self.error(id, "only signed integer casts are supported"));
                }
                (ty, Resolution::Unused)
            }
            NodeKind::Call(callee, args) if self.builtin(*callee).is_some() => {
                let builtin = self.builtin(*callee).unwrap();
                if self.tree.type_arguments.contains_key(&id) {
                    return Err(self.error(id, "intrinsics do not accept explicit type arguments"));
                }
                self.builtin_call(id, builtin, self.tree.children(args))?
            }
            NodeKind::Call(callee, args) => {
                let declaration = self.function_id(*callee)?;
                let index = self.resolve_call(id, declaration)?;
                let function = &self.specializations.functions[index as usize];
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
                let result = function.result;
                let params = function.params.clone();
                let mut borrows = HashMap::new();
                for (&arg, &param) in args.iter().zip(&params) {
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
                (result, Resolution::Function(index))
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
