//! Monomorphize reachable functions and print them as C11.

use crate::Module;
use crate::ast::*;
use crate::lexer::{Error, Symbols, fail};
use std::collections::HashMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum T {
    Void,
    Never,
    Null,
    Bool,
    I8,
    I16,
    I32,
    I64,
    Isize,
    U8,
    U16,
    U32,
    U64,
    Usize,
    F32,
    F64,
    Str,
    Ref,
    Ptr,
    Slice,
    Array,
    Tuple,
    Struct,
    Enum,
}

type Ty = u32;

#[derive(Clone, PartialEq, Eq, Hash)]
struct Type {
    kind: T,
    /// Mutability, array length, or declaration node.
    data: u32,
    args: Vec<Ty>,
}

type Env = Vec<(u32, Ty)>;

#[derive(Clone, Copy, Debug)]
enum Entity {
    Function(u32),
    Type(u32),
    Global(u32),
    Module(usize),
}

#[derive(Clone)]
struct Val {
    c: String,
    ty: Ty,
    place: bool,
}

struct Local {
    name: u32,
    c: String,
    ty: Ty,
}

struct Emitter<'a> {
    ast: &'a Ast,
    symbols: &'a Symbols,
    modules: &'a [Module],
    scopes: Vec<HashMap<u32, Entity>>,
    exports: Vec<HashMap<u32, Entity>>,
    /// Declaration node to module.
    owner: HashMap<u32, usize>,
    extends: Vec<u32>,
    types: Vec<Type>,
    type_ids: HashMap<Type, Ty>,
    instances: HashMap<(u32, Env), u32>,
    queue: Vec<(u32, Env, u32)>,
    globals: HashMap<u32, (u32, Ty)>,
    prototypes: String,
    global_text: String,
    init_text: String,
    out: String,
    counter: u32,
    // Current function.
    module: usize,
    env: Env,
    result: Ty,
    locals: Vec<Local>,
    loops: Vec<(u32, u32)>,
}

type Res = Result<Val, Error>;

pub fn translate(ast: &Ast, symbols: &Symbols, modules: &[Module]) -> Result<String, Error> {
    let mut emitter = Emitter {
        ast,
        symbols,
        modules,
        scopes: vec![HashMap::new(); modules.len()],
        exports: vec![HashMap::new(); modules.len()],
        owner: HashMap::new(),
        extends: Vec::new(),
        types: Vec::new(),
        type_ids: HashMap::new(),
        instances: HashMap::new(),
        queue: Vec::new(),
        globals: HashMap::new(),
        prototypes: String::new(),
        global_text: String::new(),
        init_text: String::new(),
        out: String::new(),
        counter: 0,
        module: 0,
        env: Vec::new(),
        result: 0,
        locals: Vec::new(),
        loops: Vec::new(),
    };
    emitter.collect()?;
    emitter.program()
}

const VOID: Ty = 0;
const NEVER: Ty = 1;
const NULL: Ty = 2;
const BOOL: Ty = 3;
const I32: Ty = 6;
const U8: Ty = 9;
const USIZE: Ty = 13;
const F64: Ty = 15;
const STR: Ty = 16;
const PRIMITIVES: &[(T, &str, &str)] = &[
    (T::Void, "void", "void"),
    (T::Never, "never", "void"),
    (T::Null, "", "int"),
    (T::Bool, "bool", "bool"),
    (T::I8, "i8", "int8_t"),
    (T::I16, "i16", "int16_t"),
    (T::I32, "i32", "int32_t"),
    (T::I64, "i64", "int64_t"),
    (T::Isize, "isize", "intptr_t"),
    (T::U8, "u8", "uint8_t"),
    (T::U16, "u16", "uint16_t"),
    (T::U32, "u32", "uint32_t"),
    (T::U64, "u64", "uint64_t"),
    (T::Usize, "usize", "uintptr_t"),
    (T::F32, "f32", "float"),
    (T::F64, "f64", "double"),
    (T::Str, "str", "doom_str"),
];

fn quoted(bytes: &[u8]) -> String {
    let mut out = String::from("\"");
    for &byte in bytes {
        match byte {
            b'"' | b'\\' | b'?' => {
                out.push('\\');
                out.push(byte as char);
            }
            32..=126 => out.push(byte as char),
            _ => out.push_str(&format!("\\{byte:03o}")),
        }
    }
    out.push('"');
    out
}

impl Emitter<'_> {
    fn text(&self, sym: u32) -> &str {
        self.symbols.text(sym)
    }
    fn bytes(&self, sym: u32) -> &[u8] {
        self.symbols.bytes(sym)
    }

    fn collect(&mut self) -> Result<(), Error> {
        for (index, module) in self.modules.iter().enumerate() {
            for &item in &module.items {
                let node = self.ast.get(item);
                self.owner.insert(item, index);
                let (entity, flags) = match node.kind {
                    K::Function => (Entity::Function(item), self.ast.word(node.d, 2)),
                    K::Struct | K::Enum | K::Interface => {
                        for method in self.ast.list(if node.kind == K::Interface {
                            node.c
                        } else {
                            self.ast.word(node.d, 0)
                        }) {
                            self.owner.insert(method, index);
                        }
                        (Entity::Type(item), self.ast.word(node.d, 2))
                    }
                    K::Alias => (Entity::Type(item), node.d),
                    K::Global => (Entity::Global(item), node.d),
                    K::Extend => {
                        for method in self.ast.list(node.c) {
                            self.owner.insert(method, index);
                        }
                        self.extends.push(item);
                        continue;
                    }
                    _ => continue,
                };
                self.scopes[index].insert(node.a, entity);
                if flags & EXPORT != 0 {
                    self.exports[index].insert(node.a, entity);
                }
            }
        }
        // Re-exports may chain across modules in any order.
        for _ in 0..4 {
            for (index, module) in self.modules.iter().enumerate() {
                for &item in &module.items {
                    let node = self.ast.get(item);
                    if node.kind != K::Import || node.d == 0 {
                        continue;
                    }
                    for pair in self.ast.list(node.b).chunks(2) {
                        if let Some(&entity) = self.exports[module.links[&item]].get(&pair[0]) {
                            self.exports[index].insert(pair[1], entity);
                        }
                    }
                }
            }
        }
        for (index, module) in self.modules.iter().enumerate() {
            for &item in &module.items {
                let node = self.ast.get(item);
                if node.kind != K::Import || node.d != 0 {
                    continue;
                }
                let target = module.links[&item];
                if node.c != 0 {
                    self.scopes[index].insert(node.c, Entity::Module(target));
                }
                for pair in self.ast.list(node.b).chunks(2) {
                    let Some(&entity) = self.exports[target].get(&pair[0]) else {
                        return fail(
                            node.start,
                            format!("module does not export '{}'", self.text(pair[0])),
                        );
                    };
                    self.scopes[index].insert(pair[1], entity);
                }
            }
        }
        for &(kind, _, _) in PRIMITIVES {
            self.intern(kind, 0, vec![]);
        }
        Ok(())
    }

    fn lookup(&self, name: u32) -> Option<Entity> {
        self.scopes[self.module]
            .get(&name)
            .or_else(|| self.exports[0].get(&name))
            .copied()
    }

    // Types

    fn intern(&mut self, kind: T, data: u32, args: Vec<Ty>) -> Ty {
        let ty = Type { kind, data, args };
        if let Some(&id) = self.type_ids.get(&ty) {
            return id;
        }
        let id = self.types.len() as Ty;
        self.types.push(ty.clone());
        self.type_ids.insert(ty, id);
        id
    }
    fn kind(&self, ty: Ty) -> T {
        self.types[ty as usize].kind
    }
    fn arg(&self, ty: Ty, index: usize) -> Ty {
        self.types[ty as usize].args[index]
    }
    fn reference(&mut self, ty: Ty, exclusive: bool) -> Ty {
        self.intern(T::Ref, exclusive as u32, vec![ty])
    }
    fn is_int(&self, ty: Ty) -> bool {
        (I32 - 2..=USIZE).contains(&ty)
    }
    fn is_float(&self, ty: Ty) -> bool {
        matches!(self.kind(ty), T::F32 | T::F64)
    }
    fn symbol(&self, text: &str) -> u32 {
        // Every spelling used here also occurs in the prelude sources.
        self.symbols.find(text).unwrap()
    }
    fn prelude(&self, name: &str) -> u32 {
        for (&sym, entity) in &self.exports[0] {
            if let Entity::Type(node) = entity
                && self.text(sym) == name
            {
                return *node;
            }
        }
        panic!("prelude does not export {name}")
    }
    fn option(&mut self, inner: Ty) -> Ty {
        let node = self.prelude("Option");
        self.intern(T::Enum, node, vec![inner])
    }
    fn is_option(&self, ty: Ty) -> bool {
        let ty = &self.types[ty as usize];
        ty.kind == T::Enum && self.text(self.ast.get(ty.data).a) == "Option"
    }

    fn describe(&self, ty: Ty) -> String {
        let info = &self.types[ty as usize];
        let args: Vec<_> = info.args.iter().map(|&arg| self.describe(arg)).collect();
        match info.kind {
            T::Ref => format!("&{}{}", ["", "mut "][info.data as usize], args[0]),
            T::Ptr => format!("*{}{}", ["const ", "mut "][info.data as usize], args[0]),
            T::Slice => format!("[]{}{}", ["", "mut "][info.data as usize], args[0]),
            T::Array => format!("[{}; {}]", args[0], info.data),
            T::Tuple => format!("({})", args.join(", ")),
            T::Struct | T::Enum => {
                format!(
                    "{}<{}>",
                    self.text(self.ast.get(info.data).a),
                    args.join(", ")
                )
            }
            _ => PRIMITIVES[ty as usize].1.into(),
        }
    }

    fn ty(&mut self, node: u32) -> Result<Ty, Error> {
        let n = self.ast.get(node);
        Ok(match n.kind {
            K::None => VOID,
            K::TyRef => {
                let inner = self.ty(n.a)?;
                self.intern(T::Ref, n.b, vec![inner])
            }
            K::TyPtr => {
                let inner = self.ty(n.a)?;
                self.intern(T::Ptr, n.b, vec![inner])
            }
            K::TySlice => {
                let inner = self.ty(n.a)?;
                self.intern(T::Slice, n.b, vec![inner])
            }
            K::TyArray => {
                let inner = self.ty(n.a)?;
                let length = self.constant(n.b)?;
                self.intern(T::Array, length as u32, vec![inner])
            }
            K::TyOption => {
                let inner = self.ty(n.a)?;
                self.option(inner)
            }
            K::TyTuple => {
                let mut args = Vec::new();
                for item in self.ast.list(n.a) {
                    args.push(self.ty(item)?);
                }
                if args.is_empty() {
                    return Ok(VOID);
                }
                self.intern(T::Tuple, 0, args)
            }
            K::TyName => {
                if n.a == 0
                    && let Some(&(_, ty)) = self.env.iter().rev().find(|(name, _)| *name == n.b)
                {
                    return Ok(ty);
                }
                let mut args = Vec::new();
                for item in self.ast.list(n.c) {
                    args.push(self.ty(item)?);
                }
                let entity = if n.a != 0 {
                    match self.lookup(n.a) {
                        Some(Entity::Module(module)) => self.exports[module].get(&n.b).copied(),
                        _ => None,
                    }
                } else {
                    self.lookup(n.b)
                };
                match entity {
                    Some(Entity::Type(decl)) => return self.declared(decl, args),
                    _ => {
                        let name = self.text(n.b);
                        if let Some(index) = PRIMITIVES.iter().position(|item| item.1 == name) {
                            return Ok(index as Ty);
                        }
                        match name {
                            "c_int" => return Ok(I32),
                            "c_long" => return Ok(I32 + 1),
                            _ => {}
                        }
                        return fail(n.start, format!("unknown type '{name}'"));
                    }
                }
            }
            _ => return fail(n.start, "type is not supported in stage 0"),
        })
    }

    fn declared(&mut self, decl: u32, args: Vec<Ty>) -> Result<Ty, Error> {
        let node = self.ast.get(decl);
        match node.kind {
            K::Alias => {
                let mut env = Env::new();
                for (param, ty) in self.ast.list(node.b).into_iter().zip(args) {
                    env.push((self.ast.get(param).a, ty));
                }
                let module = self.owner[&decl];
                self.within(module, env, |this| this.ty(node.c))
            }
            K::Interface => fail(node.start, "interface types are not supported in stage 0"),
            _ => {
                if self.ast.list(node.b).len() != args.len() {
                    return fail(
                        node.start,
                        format!("'{}' needs type arguments", self.text(node.a)),
                    );
                }
                let kind = if node.kind == K::Struct {
                    T::Struct
                } else {
                    T::Enum
                };
                Ok(self.intern(kind, decl, args))
            }
        }
    }

    fn within<R>(&mut self, module: usize, env: Env, run: impl FnOnce(&mut Self) -> R) -> R {
        let module = std::mem::replace(&mut self.module, module);
        let env = std::mem::replace(&mut self.env, env);
        let result = run(self);
        self.module = module;
        self.env = env;
        result
    }

    fn constant(&mut self, node: u32) -> Result<u64, Error> {
        let n = self.ast.get(node);
        match n.kind {
            K::Int => Ok(n.a as u64 | (n.b as u64) << 32),
            K::Name => match self.lookup(n.a) {
                Some(Entity::Global(global)) => self.constant(self.ast.get(global).c),
                _ => fail(n.start, "expected a constant"),
            },
            K::Binary => {
                let (left, right) = (self.constant(n.b)?, self.constant(n.c)?);
                Ok(match self.text(n.a) {
                    "+" => left + right,
                    "-" => left - right,
                    "*" => left * right,
                    "/" => left / right,
                    "<<" => left << right,
                    _ => return fail(n.start, "unsupported constant operator"),
                })
            }
            _ => fail(n.start, "expected a constant"),
        }
    }

    fn decl_env(&self, ty: Ty) -> Env {
        let info = &self.types[ty as usize];
        let node = self.ast.get(info.data);
        let mut env: Env = self
            .ast
            .list(node.b)
            .iter()
            .zip(&info.args)
            .map(|(&param, &arg)| (self.ast.get(param).a, arg))
            .collect();
        env.push((self.symbol("Self"), ty));
        env
    }

    fn fields(&mut self, ty: Ty) -> Result<Vec<(u32, Ty)>, Error> {
        let info = self.types[ty as usize].clone();
        let node = self.ast.get(info.data);
        let env = self.decl_env(ty);
        let module = self.owner[&info.data];
        self.within(module, env, |this| {
            let mut out = Vec::new();
            for field in this.ast.list(node.c) {
                let field = this.ast.get(field);
                out.push((field.a, this.ty(field.b)?));
            }
            Ok(out)
        })
    }

    /// Payload types of the variant with the given index.
    fn payload(&mut self, ty: Ty, variant: usize) -> Result<Vec<Ty>, Error> {
        let info = self.types[ty as usize].clone();
        let env = self.decl_env(ty);
        let module = self.owner[&info.data];
        self.within(module, env, |this| {
            let variant = this.ast.list(this.ast.get(info.data).c)[variant];
            let mut out = Vec::new();
            for param in this.ast.list(this.ast.get(variant).b) {
                out.push(this.ty(this.ast.get(param).b)?);
            }
            Ok(out)
        })
    }
    fn variant(&self, ty: Ty, name: u32) -> Option<usize> {
        let info = &self.types[ty as usize];
        if info.kind != T::Enum {
            return None;
        }
        let variants = self.ast.list(self.ast.get(info.data).c);
        variants
            .iter()
            .position(|&node| self.ast.get(node).a == name)
    }
    fn variant_count(&self, ty: Ty) -> usize {
        let decl = self.types[ty as usize].data;
        self.ast.list(self.ast.get(decl).c).len()
    }

    fn copyable(&mut self, ty: Ty) -> Result<bool, Error> {
        let info = self.types[ty as usize].clone();
        Ok(match info.kind {
            T::Ref | T::Slice => info.data == 0,
            T::Array | T::Tuple => {
                for arg in info.args {
                    if !self.copyable(arg)? {
                        return Ok(false);
                    }
                }
                true
            }
            T::Struct => {
                for method in self.ast.list(self.ast.word(self.ast.get(info.data).d, 0)) {
                    if self.text(self.ast.get(method).a) == "drop" {
                        return Ok(false);
                    }
                }
                for (_, field) in self.fields(ty)? {
                    if !self.copyable(field)? {
                        return Ok(false);
                    }
                }
                true
            }
            T::Enum => {
                for variant in 0..self.variant_count(ty) {
                    for field in self.payload(ty, variant)? {
                        if !self.copyable(field)? {
                            return Ok(false);
                        }
                    }
                }
                true
            }
            _ => true,
        })
    }

    fn c_type(&mut self, ty: Ty) -> String {
        let info = self.types[ty as usize].clone();
        match info.kind {
            T::Ref | T::Ptr => {
                let inner = self.c_type(info.args[0]);
                format!("{inner}*")
            }
            T::Slice => "doom_slice".into(),
            T::Array | T::Tuple | T::Struct | T::Enum => format!("T{ty}"),
            _ => PRIMITIVES[ty as usize].2.into(),
        }
    }
    fn field_type(&mut self, ty: Ty) -> String {
        if matches!(ty, VOID | NEVER) {
            return "char".into();
        }
        self.c_type(ty)
    }

    fn define_type(&mut self, ty: Ty, done: &mut Vec<bool>, out: &mut String) -> Result<(), Error> {
        done.resize(self.types.len(), false);
        if done[ty as usize] {
            return Ok(());
        }
        done[ty as usize] = true;
        let info = self.types[ty as usize].clone();
        let mut body = String::new();
        match info.kind {
            T::Array => {
                self.define_type(info.args[0], done, out)?;
                let item = self.field_type(info.args[0]);
                body = format!("{item} at[{}];", info.data.max(1));
            }
            T::Tuple => {
                for (index, &arg) in info.args.iter().enumerate() {
                    self.define_type(arg, done, out)?;
                    body += &format!("{} f{index}; ", self.field_type(arg));
                }
            }
            T::Struct => {
                for (index, (_, field)) in self.fields(ty)?.into_iter().enumerate() {
                    self.define_type(field, done, out)?;
                    body += &format!("{} f{index}; ", self.field_type(field));
                }
                if body.is_empty() {
                    body = "char empty;".into();
                }
            }
            T::Enum => {
                body = "uint32_t tag; union { char empty; ".into();
                for variant in 0..self.variant_count(ty) {
                    let payload = self.payload(ty, variant)?;
                    if payload.is_empty() {
                        continue;
                    }
                    body += "struct { ";
                    for (index, field) in payload.into_iter().enumerate() {
                        self.define_type(field, done, out)?;
                        body += &format!("{} f{index}; ", self.field_type(field));
                    }
                    body += &format!("}} v{variant}; ");
                }
                body += "} u;";
            }
            _ => return Ok(()),
        }
        let name = self.describe(ty);
        out.push_str(&format!("struct T{ty} {{ {body} }}; // {name}\n"));
        Ok(())
    }

    // Functions

    fn flags(&self, function: u32) -> u32 {
        self.ast.word(self.ast.get(function).d, 2)
    }

    fn instance(&mut self, function: u32, env: Env) -> Result<String, Error> {
        let node = self.ast.get(function);
        if self.flags(function) & EXTERN_C != 0 {
            let name = self.text(node.a).to_string();
            if self.instances.insert((function, Vec::new()), 0).is_none() {
                if self.ast.word(node.d, 1) != 0 {
                    self.queue.push((function, Vec::new(), 0));
                }
                let module = self.owner[&function];
                let prototype =
                    self.within(module, Vec::new(), |this| this.prototype(function, &name))?;
                self.prototypes += &format!("extern {prototype};\n");
            }
            return Ok(name);
        }
        let key = (function, env);
        let id = match self.instances.get(&key) {
            Some(&id) => id,
            None => {
                let id = self.instances.len() as u32 + 1;
                self.instances.insert(key.clone(), id);
                self.queue.push((key.0, key.1.clone(), id));
                let module = self.owner[&function];
                let name = format!("d{id}_{}", self.text(node.a));
                let prototype =
                    self.within(module, key.1, |this| this.prototype(function, &name))?;
                self.prototypes += &format!("static {prototype};\n");
                id
            }
        };
        Ok(format!("d{id}_{}", self.text(node.a)))
    }

    fn prototype(&mut self, function: u32, name: &str) -> Result<String, Error> {
        let node = self.ast.get(function);
        let result = self.ty(self.ast.word(node.d, 0))?;
        let mut params = Vec::new();
        for (index, param) in self.ast.list(node.c).into_iter().enumerate() {
            let ty = self.ty(self.ast.get(param).b)?;
            params.push(format!("{} p{index}", self.field_type(ty)));
        }
        let params = if params.is_empty() {
            "void".into()
        } else {
            params.join(", ")
        };
        Ok(format!("{} {name}({params})", self.c_type(result)))
    }

    fn body(&mut self, function: u32, env: Env, id: u32) -> Result<String, Error> {
        let node = self.ast.get(function);
        self.module = self.owner[&function];
        self.env = env;
        self.locals.clear();
        self.loops.clear();
        self.out.clear();
        self.result = self.ty(self.ast.word(node.d, 0))?;
        let name = if id == 0 {
            self.text(node.a).to_string()
        } else {
            format!("d{id}_{}", self.text(node.a))
        };
        let mut prototype = self.prototype(function, &name)?;
        for (index, param) in self.ast.list(node.c).into_iter().enumerate() {
            let param = self.ast.get(param);
            let ty = self.ty(param.b)?;
            self.locals.push(Local {
                name: param.a,
                c: format!("p{index}"),
                ty,
            });
        }
        if id != 0 {
            prototype = format!("static {prototype}");
        }
        let block = self.ast.word(node.d, 1);
        self.block(block)?;
        if self.result != VOID {
            self.out += "doom_rt_unreachable();\n";
        }
        Ok(format!("{prototype} {{\n{}}}\n", self.out))
    }

    fn program(&mut self) -> Result<String, Error> {
        let root = 1;
        let Some(&Entity::Function(main)) = self.scopes[root].get(&self.symbol("main")) else {
            return fail(1, "missing 'main' function");
        };
        let entry = self.instance(main, Vec::new())?;
        let mut bodies = String::new();
        let mut next = 0;
        while next < self.queue.len() {
            let (function, env, id) = self.queue[next].clone();
            bodies += &self.body(function, env, id)?;
            next += 1;
        }
        let mut types = String::new();
        for (index, ty) in self.types.iter().enumerate() {
            if matches!(ty.kind, T::Array | T::Tuple | T::Struct | T::Enum) {
                types += &format!("typedef struct T{index} T{index};\n");
            }
        }
        let mut done = Vec::new();
        let mut index = 0;
        while index < self.types.len() {
            self.define_type(index as Ty, &mut done, &mut types)?;
            index += 1;
        }
        Ok(format!(
            "#include \"doom_rt.h\"\n{types}{}{}{bodies}int main(int argc, char** argv) {{\ndoom_rt_start(argc, argv);\n{}return doom_rt_finish({entry}());\n}}\n",
            self.prototypes, self.global_text, self.init_text
        ))
    }

    // Statements

    fn fresh(&mut self) -> u32 {
        self.counter += 1;
        self.counter
    }
    fn line(&mut self, text: &str) {
        self.out.push_str(text);
        self.out.push('\n');
    }
    fn temp(&mut self, ty: Ty, value: &str) -> Val {
        let name = format!("t{}", self.fresh());
        let c = self.field_type(ty);
        self.line(&format!("{c} {name} = {value};"));
        Val {
            c: name,
            ty,
            place: true,
        }
    }
    fn declare(&mut self, ty: Ty) -> Val {
        let name = format!("t{}", self.fresh());
        let c = self.field_type(ty);
        self.line(&format!("{c} {name};"));
        Val {
            c: name,
            ty,
            place: true,
        }
    }
    fn location(&self, node: u32) -> String {
        let start = self.ast.get(node).start;
        let place = crate::locate(self.modules, start);
        quoted(place.as_bytes())
    }

    fn block(&mut self, node: u32) -> Result<Option<Val>, Error> {
        self.block_with(node, None)
    }

    fn block_with(&mut self, node: u32, want: Option<Ty>) -> Result<Option<Val>, Error> {
        let n = self.ast.get(node);
        let depth = self.locals.len();
        for item in self.ast.list(n.a) {
            self.statement(item)?;
        }
        let tail = if n.b != 0 {
            Some(self.expr(n.b, want)?)
        } else {
            None
        };
        self.locals.truncate(depth);
        Ok(tail)
    }

    fn bind(&mut self, pattern: u32, value: Val) -> Result<(), Error> {
        let n = self.ast.get(pattern);
        match n.kind {
            K::PatWild => {}
            K::PatBind => {
                let local = self.temp(value.ty, &value.c);
                self.locals.push(Local {
                    name: n.a,
                    c: local.c,
                    ty: value.ty,
                });
            }
            K::PatTuple => {
                let borrowed = self.kind(value.ty) == T::Ref;
                let value = self.temp(value.ty, &value.c);
                let value = self.deref(value);
                for (index, item) in self.ast.list(n.a).into_iter().enumerate() {
                    let mut ty = self.arg(value.ty, index);
                    let mut c = format!("{}.f{index}", value.c);
                    if borrowed {
                        ty = self.reference(ty, false);
                        c = format!("&{c}");
                    }
                    self.bind(item, Val { c, ty, place: true })?;
                }
            }
            _ => return fail(n.start, "unsupported binding pattern"),
        }
        Ok(())
    }

    fn statement(&mut self, node: u32) -> Result<(), Error> {
        let n = self.ast.get(node);
        let depth = self.locals.len();
        match n.kind {
            K::Block => {
                self.line("{");
                self.block(node)?;
                self.line("}");
            }
            K::Unsafe => return self.statement(n.a),
            K::Let => {
                let want = if n.b != 0 { Some(self.ty(n.b)?) } else { None };
                let value = self.expr(n.c, want)?;
                self.bind(n.a, value)?;
            }
            K::Return => {
                if n.a == 0 {
                    self.line("return;");
                } else {
                    let value = self.expr(n.a, Some(self.result))?;
                    if value.ty == VOID {
                        self.line("return;");
                    } else if value.ty != NEVER {
                        self.line(&format!("return {};", value.c));
                    }
                }
            }
            K::If => {
                let test = self.expr(n.a, Some(BOOL))?;
                self.line(&format!("if ({}) {{", test.c));
                self.block(n.b)?;
                self.line("}");
                if n.c != 0 {
                    self.line("else {");
                    self.statement(n.c)?;
                    self.line("}");
                }
            }
            K::While | K::For => {
                let (exit, next) = (self.fresh(), self.fresh());
                self.line("{");
                let (test, update, body) = if n.kind == K::While {
                    (n.a, 0, n.b)
                } else {
                    if n.a != 0 {
                        self.statement(n.a)?;
                    }
                    (n.b, n.c, n.d)
                };
                self.line("for (;;) {");
                if test != 0 {
                    let test = self.expr(test, Some(BOOL))?;
                    self.line(&format!("if (!({})) break;", test.c));
                }
                self.loops.push((exit, next));
                self.line("{");
                self.block(body)?;
                self.line(&format!("}}\nL{next}:;"));
                self.loops.pop();
                if update != 0 {
                    self.statement(update)?;
                }
                self.line(&format!("}}\nL{exit}:;\n}}"));
            }
            K::ForOf => {
                self.line("{");
                self.for_of(n)?;
                self.line("}");
            }
            K::Break | K::Continue => {
                let &(exit, next) = self.loops.last().unwrap();
                let target = if n.kind == K::Break { exit } else { next };
                self.line(&format!("goto L{target};"));
            }
            K::Expr => {
                self.expr(n.a, None)?;
            }
            K::Assign => {
                if self.ast.get(n.a).kind == K::Name && self.text(self.ast.get(n.a).a) == "_" {
                    self.expr(n.b, None)?;
                    return Ok(());
                }
                let target = self.expr(n.a, None)?;
                let target = self.value_place(target);
                if n.c == 0 {
                    let value = self.expr(n.b, Some(target.ty))?;
                    self.line(&format!("{} = {};", target.c, value.c));
                } else {
                    let slot = self.fresh();
                    let c = self.c_type(target.ty);
                    self.line(&format!("{c}* a{slot} = &{};", target.c));
                    let left = Val {
                        c: format!("(*a{slot})"),
                        ty: target.ty,
                        place: true,
                    };
                    let shift = matches!(self.text(n.c), "<<" | ">>");
                    let want = if shift && self.ast.get(n.b).kind != K::Int {
                        None
                    } else {
                        Some(target.ty)
                    };
                    let right = self.expr(n.b, want)?;
                    let value = self.arithmetic(node, n.c, left.clone(), right)?;
                    self.line(&format!("{} = {};", left.c, value.c));
                }
            }
            _ => return fail(n.start, "statement is not supported in stage 0"),
        }
        if n.kind != K::Let {
            self.locals.truncate(depth);
        }
        Ok(())
    }

    fn for_of(&mut self, n: Node) -> Result<(), Error> {
        let (exit, next) = (self.fresh(), self.fresh());
        let depth = self.locals.len();
        let items = self.ast.get(n.b);
        if items.kind == K::Range {
            let (start, end) = self.pair(items.a, items.b, None)?;
            let index = self.temp(start.ty, &start.c);
            let end = self.temp(start.ty, &end.c);
            let c = self.c_type(start.ty);
            let less = if items.c == 1 { "<=" } else { "<" };
            self.line(&format!("bool more = {} {less} {};", index.c, end.c));
            self.line("while (more) {");
            self.loops.push((exit, next));
            self.bind(n.a, index.clone())?;
            self.line("{");
            self.block(n.c)?;
            self.line(&format!("}}\nL{next}:;"));
            if items.c == 1 {
                self.line(&format!(
                    "more = {0} < {1}; if (more) {0} = ({c})({0} + 1);",
                    index.c, end.c
                ));
            } else {
                self.line(&format!(
                    "{0} = ({c})({0} + 1); more = {0} < {1};",
                    index.c, end.c
                ));
            }
        } else {
            let value = self.expr(n.b, None)?;
            if let Some(slice) = self.as_slice(value.clone())? {
                let slice = self.temp(slice.ty, &slice.c);
                let element = self.arg(slice.ty, 0);
                let exclusive = self.types[slice.ty as usize].data == 1;
                let index = self.temp(USIZE, "0");
                self.line(&format!(
                    "for (; {0} < {1}.len; {0}++) {{",
                    index.c, slice.c
                ));
                self.loops.push((exit, next));
                let c = self.c_type(element);
                let place = format!("(({c}*){}.ptr)[{}]", slice.c, index.c);
                let ty = self.reference(element, exclusive);
                let bound = Val {
                    c: format!("&{place}"),
                    ty,
                    place: false,
                };
                self.bind(n.a, bound)?;
            } else {
                let iterator = if value.place {
                    value
                } else {
                    self.temp(value.ty, &value.c)
                };
                self.line("for (;;) {");
                self.loops.push((exit, next));
                let sym = self.symbol("next");
                let item = self.method_call(n.b, iterator, sym, &[], &[], None)?;
                self.line(&format!("if ({}.tag == 0) break;", item.c));
                let payload = self.arg(item.ty, 0);
                let c = format!("{}.u.v1.f0", item.c);
                self.bind(
                    n.a,
                    Val {
                        c,
                        ty: payload,
                        place: true,
                    },
                )?;
            }
            self.line("{");
            self.block(n.c)?;
            self.line(&format!("}}\nL{next}:;"));
        }
        self.loops.pop();
        self.line(&format!("}}\nL{exit}:;"));
        self.locals.truncate(depth);
        Ok(())
    }

    // Expressions

    fn deref(&mut self, value: Val) -> Val {
        let mut value = value;
        while matches!(self.kind(value.ty), T::Ref) {
            value = Val {
                c: format!("(*{})", value.c),
                ty: self.arg(value.ty, 0),
                place: true,
            };
        }
        value
    }
    /// Locals of reference type are assigned directly, other references through.
    fn value_place(&mut self, value: Val) -> Val {
        value
    }
    fn address(&mut self, value: Val) -> String {
        if value.place {
            if let Some(inner) = value.c.strip_prefix("(*").and_then(|c| c.strip_suffix(")"))
                && inner.bytes().all(|byte| byte.is_ascii_alphanumeric())
            {
                return inner.into();
            }
            return format!("&{}", value.c);
        }
        let value = self.temp(value.ty, &value.c);
        format!("&{}", value.c)
    }
    fn as_slice(&mut self, value: Val) -> Result<Option<Val>, Error> {
        match self.kind(value.ty) {
            T::Slice => return Ok(Some(value)),
            T::Str => return Ok(None),
            _ => {}
        }
        let exclusive = self.kind(value.ty) == T::Ref && self.types[value.ty as usize].data == 1;
        let base = self.deref(value);
        match self.kind(base.ty) {
            T::Slice => Ok(Some(base)),
            T::Array => {
                let element = self.arg(base.ty, 0);
                let length = self.types[base.ty as usize].data;
                let address = self.address(base);
                let ty = self.intern(T::Slice, exclusive as u32, vec![element]);
                let c = format!("(doom_slice){{(void*)({address})->at, {length}}}");
                Ok(Some(Val {
                    c,
                    ty,
                    place: false,
                }))
            }
            T::Struct => {
                let name = self.symbol(if exclusive { "asMutSlice" } else { "asSlice" });
                if self.method(base.ty, name)?.is_none() {
                    return Ok(None);
                }
                self.method_call(0, base, name, &[], &[], None).map(Some)
            }
            _ => Ok(None),
        }
    }

    fn coerce(&mut self, node: u32, value: Val, want: Option<Ty>) -> Res {
        let Some(want) = want else {
            return Ok(value);
        };
        if value.ty == want || matches!(value.ty, NEVER) || matches!(want, VOID | NEVER) {
            return Ok(value);
        }
        let (from, to) = (self.kind(value.ty), self.kind(want));
        if value.ty == NULL && self.is_option(want) {
            let c = self.c_type(want);
            return Ok(Val {
                c: format!("({c}){{0}}"),
                ty: want,
                place: false,
            });
        }
        if to == T::Str && matches!(from, T::Ref | T::Struct) {
            let base = self.deref(value.clone());
            if base.ty == STR {
                return Ok(base);
            }
            let name = self.symbol("asStr");
            if self.method(base.ty, name)?.is_some() {
                return self.method_call(node, base, name, &[], &[], None);
            }
        }
        if to == T::Slice
            && from != T::Slice
            && let Some(mut slice) = self.as_slice(value.clone())?
        {
            slice.ty = want;
            return Ok(slice);
        }
        if matches!(
            (from, to),
            (T::Slice, T::Slice) | (T::Ref, T::Ref) | (T::Ref | T::Ptr, T::Ptr)
        ) && self.arg(value.ty, 0) == self.arg(want, 0)
        {
            return Ok(Val {
                ty: want,
                place: false,
                ..value
            });
        }
        if from == T::Ref {
            let inner = self.arg(value.ty, 0);
            if inner == want || self.kind(inner) == T::Ref {
                let value = Val {
                    c: format!("(*{})", value.c),
                    ty: inner,
                    place: true,
                };
                return self.coerce(node, value, Some(want));
            }
        }
        if self.is_option(want) {
            let inner = self.arg(want, 0);
            let value = self.coerce(node, value, Some(inner))?;
            let c = self.c_type(want);
            let c = format!("({c}){{.tag = 1, .u.v1 = {{{}}}}}", value.c);
            return Ok(Val {
                c,
                ty: want,
                place: false,
            });
        }
        let message = format!(
            "expected {}, found {}",
            self.describe(want),
            self.describe(value.ty)
        );
        fail(self.ast.get(node).start, message)
    }

    fn expr(&mut self, node: u32, want: Option<Ty>) -> Res {
        let inner = want.map(|ty| {
            if self.is_option(ty) {
                self.arg(ty, 0)
            } else {
                ty
            }
        });
        let value = self.raw(node, inner, want)?;
        self.coerce(node, value, want)
    }

    fn literal(&self, node: u32) -> bool {
        let n = self.ast.get(node);
        match n.kind {
            K::Int | K::Float | K::Null => true,
            K::Unary => self.literal(n.b),
            K::Binary => {
                self.literal(n.b)
                    && self.literal(n.c)
                    && !matches!(self.text(n.a), "==" | "<" | ">")
            }
            _ => false,
        }
    }

    /// Lower both operands, letting a literal adopt the type of the other side.
    fn pair(&mut self, left: u32, right: u32, want: Option<Ty>) -> Result<(Val, Val), Error> {
        if self.literal(left) && !self.literal(right) {
            let right = self.expr(right, want)?;
            let right = self.deref(right);
            let ty = right.ty;
            return Ok((self.expr(left, Some(ty))?, right));
        }
        let left = self.expr(left, want)?;
        let mut left = self.deref(left);
        if !self.literal(right) && left.place {
            left = self.temp(left.ty, &left.c);
        }
        let hint = if left.ty == NULL { None } else { Some(left.ty) };
        let right = if self.literal(right) {
            self.expr(right, hint)?
        } else {
            self.raw(right, hint, hint)?
        };
        let right = self.deref(right);
        Ok((left, right))
    }

    fn string(&self, sym: u32) -> String {
        let bytes = self.bytes(sym);
        format!("DOOM_STR({}, {})", quoted(bytes), bytes.len())
    }

    fn raw(&mut self, node: u32, want: Option<Ty>, whole: Option<Ty>) -> Res {
        let n = self.ast.get(node);
        let rvalue = |c: String, ty: Ty| {
            Ok(Val {
                c,
                ty,
                place: false,
            })
        };
        match n.kind {
            K::Int => {
                let value = n.a as u64 | (n.b as u64) << 32;
                let ty = want
                    .filter(|&ty| self.is_int(ty) || self.is_float(ty))
                    .unwrap_or(I32);
                let c = self.c_type(ty);
                rvalue(
                    format!(
                        "(({c}){value}u{})",
                        if value >> 32 != 0 { "ll" } else { "" }
                    ),
                    ty,
                )
            }
            K::Float => {
                let ty = want.filter(|&ty| self.is_float(ty)).unwrap_or(F64);
                let text = self.text(n.a).to_string();
                let suffix = if self.kind(ty) == T::F32 { "f" } else { "" };
                rvalue(format!("{text}{suffix}"), ty)
            }
            K::Str => rvalue(self.string(n.a), STR),
            K::CStr => {
                let ty = self.intern(T::Ptr, 0, vec![U8]);
                rvalue(format!("(uint8_t*){}", quoted(self.bytes(n.a))), ty)
            }
            K::Bool => rvalue(if n.a == 1 { "true" } else { "false" }.into(), BOOL),
            K::Null => rvalue("0".into(), NULL),
            K::Name => self.name(node, n, whole),
            K::Unsafe | K::Block => {
                match self.block_with(if n.kind == K::Block { node } else { n.a }, whole)? {
                    Some(value) => Ok(value),
                    None => rvalue(String::new(), VOID),
                }
            }
            K::Unary => {
                let op = self.text(n.a).to_string();
                let value = self.expr(n.b, want)?;
                let value = self.deref(value);
                let c = self.c_type(value.ty);
                match &op[..] {
                    "!" => rvalue(format!("(!{})", value.c), BOOL),
                    "~" => rvalue(format!("(({c})~{})", value.c), value.ty),
                    _ => rvalue(format!("(({c})-{})", value.c), value.ty),
                }
            }
            K::Borrow => {
                let inner = want
                    .filter(|&ty| self.kind(ty) == T::Ref)
                    .map(|ty| self.arg(ty, 0));
                let target = self.ast.get(n.a);
                if target.kind == K::Index && self.ast.get(target.b).kind == K::Range {
                    return self.slice_range(n.a, n.b == 1);
                }
                let value = self.raw(n.a, inner, inner)?;
                if self.kind(value.ty) == T::Ref && value.place && self.ast.get(n.a).kind == K::Name
                {
                    return Ok(Val {
                        place: false,
                        ..value
                    });
                }
                if self.kind(value.ty) == T::Slice && inner.is_none() {
                    return Ok(value);
                }
                let ty = self.reference(value.ty, n.b == 1);
                let c = self.address(value);
                rvalue(format!("({c})"), ty)
            }
            K::Deref => {
                let value = self.raw(n.a, None, None)?;
                if !matches!(self.kind(value.ty), T::Ref | T::Ptr) {
                    return fail(
                        n.start,
                        format!("cannot dereference {}", self.describe(value.ty)),
                    );
                }
                let ty = self.arg(value.ty, 0);
                Ok(Val {
                    c: format!("(*{})", value.c),
                    ty,
                    place: true,
                })
            }
            K::Binary => self.binary(node, n, want),
            K::Cast => {
                let to = self.ty(n.b)?;
                let hint = Some(to).filter(|&to| self.literal(n.a) && self.is_int(to));
                let mut value = self.expr(n.a, hint)?;
                if self.kind(to) != T::Ptr {
                    value = self.deref(value);
                }
                let c = self.c_type(to);
                if self.kind(value.ty) == T::Enum {
                    return rvalue(format!("(({c}){}.tag)", value.c), to);
                }
                if self.is_int(value.ty) && self.is_int(to) && value.ty != to {
                    let place = self.location(node);
                    let out = self.declare(to);
                    self.line(&format!(
                        "if (__builtin_add_overflow({}, 0, &{})) doom_rt_trap(\"integer cast out of range\", {place});",
                        value.c, out.c
                    ));
                    return Ok(out);
                }
                rvalue(format!("(({c}){})", value.c), to)
            }
            K::Ternary | K::If => {
                let test = self.expr(n.a, Some(BOOL))?;
                let saved = std::mem::take(&mut self.out);
                // A literal branch adopts the type of the other one.
                let swap = whole.is_none() && self.literal(n.b) && !self.literal(n.c);
                let (first, second) = if swap { (n.c, n.b) } else { (n.b, n.c) };
                let one = self.expr(first, whole)?;
                let one_text = std::mem::take(&mut self.out);
                let ty = if one.ty == NEVER { whole } else { Some(one.ty) };
                let two = self.expr(second, ty)?;
                let two_text = std::mem::replace(&mut self.out, saved);
                let (yes, yes_text, no, no_text) = if swap {
                    (two, two_text, one, one_text)
                } else {
                    (one, one_text, two, two_text)
                };
                let ty = if yes.ty == NEVER { no.ty } else { yes.ty };
                let out = self.declare(ty);
                let store = |value: &Val, out: &Val| {
                    if matches!(value.ty, NEVER | VOID) {
                        String::new()
                    } else {
                        format!("{} = {};\n", out.c, value.c)
                    }
                };
                self.out += &format!(
                    "if ({}) {{\n{yes_text}{}}} else {{\n{no_text}{}}}\n",
                    test.c,
                    store(&yes, &out),
                    store(&no, &out)
                );
                Ok(out)
            }
            K::Member => self.member(node, n, whole),
            K::Index => self.index(node, n),
            K::Call => self.call(node, n, whole),
            K::StructLit => {
                let head = self.ast.get(n.a);
                let decl = match self.type_entity(head) {
                    Some(decl) => decl,
                    None => return fail(n.start, "unknown struct"),
                };
                let ty = if head.c == 0 && !self.ast.list(self.ast.get(decl).b).is_empty() {
                    match want {
                        Some(ty) if self.types[ty as usize].data == decl => ty,
                        _ => return fail(n.start, "struct literal needs type arguments"),
                    }
                } else {
                    self.ty(n.a)?
                };
                let fields = self.fields(ty)?;
                let mut text = Vec::new();
                for item in self.ast.list(n.b) {
                    let init = self.ast.get(item);
                    let Some(index) = fields.iter().position(|field| field.0 == init.a) else {
                        return fail(init.start, "unknown struct field");
                    };
                    let value = self.expr(init.b, Some(fields[index].1))?;
                    text.push(format!(".f{index} = {}", value.c));
                }
                if text.len() != fields.len() {
                    return fail(n.start, "missing struct field");
                }
                let c = self.c_type(ty);
                let text = if text.is_empty() {
                    "0".into()
                } else {
                    text.join(", ")
                };
                let value = format!("({c}){{{text}}}");
                Ok(self.temp(ty, &value))
            }
            K::Array => {
                let hint = want
                    .filter(|&ty| matches!(self.kind(ty), T::Array | T::Slice))
                    .map(|ty| self.arg(ty, 0));
                let mut element = hint;
                let mut text = Vec::new();
                for item in self.ast.list(n.a) {
                    let value = self.expr(item, element)?;
                    element = element.or(Some(value.ty));
                    text.push(value.c);
                }
                let Some(element) = element else {
                    return fail(n.start, "empty array needs a type");
                };
                let ty = self.intern(T::Array, text.len() as u32, vec![element]);
                let c = self.c_type(ty);
                if text.is_empty() {
                    text.push("0".into());
                }
                Ok(self.temp(ty, &format!("({c}){{{{{}}}}}", text.join(", "))))
            }
            K::Repeat => {
                let hint = want
                    .filter(|&ty| self.kind(ty) == T::Array)
                    .map(|ty| self.arg(ty, 0));
                let value = self.expr(n.a, hint)?;
                let count = self.constant(n.b)?;
                let ty = self.intern(T::Array, count as u32, vec![value.ty]);
                let out = self.declare(ty);
                self.line(&format!(
                    "for (size_t i = 0; i < {count}; i++) {}.at[i] = {};",
                    out.c, value.c
                ));
                Ok(out)
            }
            K::Tuple => {
                let mut types = Vec::new();
                let mut text = Vec::new();
                for (index, item) in self.ast.list(n.a).into_iter().enumerate() {
                    let hint = want
                        .filter(|&ty| self.kind(ty) == T::Tuple)
                        .map(|ty| self.arg(ty, index));
                    let value = self.expr(item, hint)?;
                    types.push(value.ty);
                    text.push(value.c);
                }
                let ty = self.intern(T::Tuple, 0, types);
                let c = self.c_type(ty);
                Ok(self.temp(ty, &format!("({c}){{{}}}", text.join(", "))))
            }
            K::Match => self.matching(n, whole),
            K::Try => {
                let value = self.expr(n.a, None)?;
                let value = self.temp(value.ty, &value.c);
                let result = self.c_type(self.result);
                if self.is_option(value.ty) {
                    self.line(&format!(
                        "if ({}.tag == 0) return ({result}){{0}};",
                        value.c
                    ));
                    let ty = self.arg(value.ty, 0);
                    return Ok(Val {
                        c: format!("{}.u.v1.f0", value.c),
                        ty,
                        place: true,
                    });
                }
                self.line(&format!(
                    "if ({0}.tag == 1) return ({result}){{.tag = 1, .u.v1 = {{{0}.u.v1.f0}}}};",
                    value.c
                ));
                let ty = self.arg(value.ty, 0);
                if ty == VOID {
                    return rvalue(String::new(), VOID);
                }
                Ok(Val {
                    c: format!("{}.u.v0.f0", value.c),
                    ty,
                    place: true,
                })
            }
            K::Unwrap => {
                let value = self.expr(n.a, None)?;
                let value = self.deref(value);
                let value = if value.place {
                    value
                } else {
                    self.temp(value.ty, &value.c)
                };
                let place = self.location(node);
                self.line(&format!(
                    "if ({}.tag == 0) doom_rt_trap(\"value is null\", {place});",
                    value.c
                ));
                let ty = self.arg(value.ty, 0);
                Ok(Val {
                    c: format!("{}.u.v1.f0", value.c),
                    ty,
                    place: true,
                })
            }
            K::Template => {
                let string = self.prelude("String");
                let string = self.declared(string, vec![])?;
                let name = self.symbol("new");
                let (function, env) = self.method(string, name)?.unwrap();
                let new = self.instance(function, env)?;
                let out = self.temp(string, &format!("{new}()"));
                for part in self.ast.list(n.a) {
                    let node = self.ast.get(part);
                    let value = if node.kind == K::Str {
                        if self.bytes(node.a).is_empty() {
                            continue;
                        }
                        let c = self.string(node.a);
                        self.temp(STR, &c)
                    } else {
                        let value = self.expr(part, None)?;
                        let value = self.deref(value);
                        if value.place {
                            value
                        } else {
                            self.temp(value.ty, &value.c)
                        }
                    };
                    let name = self.symbol("format");
                    let Some((function, env)) = self.method(value.ty, name)? else {
                        let ty = self.describe(value.ty);
                        return fail(node.start, format!("{ty} does not implement Display"));
                    };
                    let format = self.instance(function, env)?;
                    let address = self.address(value);
                    self.line(&format!("{format}({address}, &{});", out.c));
                }
                Ok(out)
            }
            _ => fail(n.start, format!("{:?} is not supported in stage 0", n.kind)),
        }
    }

    fn type_entity(&self, n: Node) -> Option<u32> {
        let entity = if n.a != 0 {
            match self.lookup(n.a)? {
                Entity::Module(module) => *self.exports[module].get(&n.b)?,
                _ => return None,
            }
        } else {
            self.lookup(n.b)?
        };
        match entity {
            Entity::Type(decl) => Some(decl),
            _ => None,
        }
    }

    fn global(&mut self, node: u32) -> Res {
        let n = self.ast.get(node);
        if let Some(&(id, ty)) = self.globals.get(&node) {
            return Ok(Val {
                c: format!("g{id}"),
                ty,
                place: true,
            });
        }
        let module = self.owner[&node];
        self.within(module, Vec::new(), |this| {
            let want = if n.b != 0 { Some(this.ty(n.b)?) } else { None };
            if this.literal(n.c) && n.d & MUTABLE == 0 {
                return this.expr(n.c, want);
            }
            let saved = std::mem::take(&mut this.out);
            let locals = std::mem::take(&mut this.locals);
            let value = this.expr(n.c, want)?;
            let text = std::mem::replace(&mut this.out, saved);
            this.locals = locals;
            let id = this.fresh();
            let c = this.c_type(value.ty);
            this.global_text += &format!("static {c} g{id};\n");
            this.init_text += &format!("{{\n{text}g{id} = {};\n}}\n", value.c);
            this.globals.insert(node, (id, value.ty));
            Ok(Val {
                c: format!("g{id}"),
                ty: value.ty,
                place: true,
            })
        })
    }

    fn name(&mut self, node: u32, n: Node, want: Option<Ty>) -> Res {
        if let Some(local) = self.locals.iter().rev().find(|local| local.name == n.a) {
            return Ok(Val {
                c: local.c.clone(),
                ty: local.ty,
                place: true,
            });
        }
        match self.lookup(n.a) {
            Some(Entity::Global(global)) => self.global(global),
            _ => {
                if let Some(value) = self.bare_variant(node, n.a, &[], want)? {
                    return Ok(value);
                }
                fail(n.start, format!("unknown name '{}'", self.text(n.a)))
            }
        }
    }

    /// Construct a prelude variant such as `Ok(value)` from the expected type.
    fn bare_variant(
        &mut self,
        node: u32,
        name: u32,
        args: &[u32],
        want: Option<Ty>,
    ) -> Result<Option<Val>, Error> {
        let owner = match self.text(name) {
            "Some" | "None" => "Option",
            "Ok" | "Err" => "Result",
            _ => return Ok(None),
        };
        let decl = self.prelude(owner);
        match want {
            Some(ty) if self.types[ty as usize].data == decl => {
                self.construct(node, ty, name, args).map(Some)
            }
            _ if self.text(name) == "Some" => {
                let value = self.expr(args[0], None)?;
                let ty = self.option(value.ty);
                self.coerce(node, value, Some(ty)).map(Some)
            }
            _ => fail(self.ast.get(node).start, "variant needs an expected type"),
        }
    }

    fn construct(&mut self, node: u32, ty: Ty, name: u32, args: &[u32]) -> Res {
        let Some(variant) = self.variant(ty, name) else {
            return fail(
                self.ast.get(node).start,
                format!("{} has no variant '{}'", self.describe(ty), self.text(name)),
            );
        };
        let payload = self.payload(ty, variant)?;
        let mut text = Vec::new();
        for (&arg, &field) in args.iter().zip(&payload) {
            text.push(self.expr(arg, Some(field))?.c);
        }
        let c = self.c_type(ty);
        let value = if text.is_empty() {
            format!("({c}){{.tag = {variant}}}")
        } else {
            format!(
                "({c}){{.tag = {variant}, .u.v{variant} = {{{}}}}}",
                text.join(", ")
            )
        };
        Ok(self.temp(ty, &value))
    }

    fn arithmetic(&mut self, node: u32, op: u32, left: Val, right: Val) -> Res {
        let op = self.text(op).to_string();
        let ty = left.ty;
        let c = self.c_type(ty);
        let rvalue = |c: String| {
            Ok(Val {
                c,
                ty,
                place: false,
            })
        };
        if self.is_float(ty) {
            return rvalue(format!("({} {op} {})", left.c, right.c));
        }
        if !self.is_int(ty) && !(self.kind(ty) == T::Bool && matches!(&op[..], "&" | "|" | "^")) {
            let message = format!("operator {op} does not accept {}", self.describe(ty));
            return fail(self.ast.get(node).start, message);
        }
        let place = self.location(node);
        let builtin = match &op[..] {
            "+" => "add",
            "-" => "sub",
            "*" => "mul",
            "/" | "%" => {
                let right = if right.place {
                    right
                } else {
                    self.temp(right.ty, &right.c)
                };
                self.line(&format!(
                    "if ({} == 0) doom_rt_trap(\"division by zero\", {place});",
                    right.c
                ));
                return rvalue(format!("(({c})({} {op} {}))", left.c, right.c));
            }
            "<<" | ">>" => {
                return rvalue(format!(
                    "(({c})({} {op} doom_rt_shift({}, sizeof({c}) * 8, {place})))",
                    left.c, right.c
                ));
            }
            _ => return rvalue(format!("(({c})({} {op} {}))", left.c, right.c)),
        };
        let out = self.declare(ty);
        self.line(&format!(
            "if (__builtin_{builtin}_overflow({}, {}, &{})) doom_rt_trap(\"integer overflow\", {place});",
            left.c, right.c, out.c
        ));
        Ok(out)
    }

    /// View a String as `str` when the other operand is a `str`.
    fn same_text(&mut self, left: Val, right: Val) -> Result<(Val, Val), Error> {
        let as_str = self.symbol("asStr");
        if left.ty == STR
            && self.kind(right.ty) == T::Struct
            && self.method(right.ty, as_str)?.is_some()
        {
            return Ok((left, self.method_call(0, right, as_str, &[], &[], None)?));
        }
        if right.ty == STR
            && self.kind(left.ty) == T::Struct
            && self.method(left.ty, as_str)?.is_some()
        {
            return Ok((self.method_call(0, left, as_str, &[], &[], None)?, right));
        }
        Ok((left, right))
    }

    fn binary(&mut self, node: u32, n: Node, want: Option<Ty>) -> Res {
        let op = self.text(n.a).to_string();
        let rvalue = |c: String, ty: Ty| {
            Ok(Val {
                c,
                ty,
                place: false,
            })
        };
        match &op[..] {
            "&&" | "||" => {
                let left = self.expr(n.b, Some(BOOL))?;
                let out = self.temp(BOOL, &left.c);
                let not = if op == "||" { "!" } else { "" };
                self.line(&format!("if ({not}{}) {{", out.c));
                let right = self.expr(n.c, Some(BOOL))?;
                self.line(&format!("{} = {};\n}}", out.c, right.c));
                Ok(out)
            }
            "??" => {
                let left = self.expr(n.b, None)?;
                let left = self.temp(left.ty, &left.c);
                let ty = self.arg(left.ty, 0);
                let out = self.declare(ty);
                self.line(&format!(
                    "if ({0}.tag == 1) {{ {1} = {0}.u.v1.f0; }} else {{",
                    left.c, out.c
                ));
                let right = self.expr(n.c, Some(ty))?;
                if right.ty != NEVER {
                    self.line(&format!("{} = {};", out.c, right.c));
                }
                self.line("}");
                Ok(out)
            }
            "==" | "!=" => {
                let (left, right) = self.pair(n.b, n.c, None)?;
                let (left, right) = self.same_text(left, right)?;
                let not = if op == "!=" { "!" } else { "" };
                let text = match self.kind(left.ty) {
                    T::Str => format!("doom_rt_str_equal({}, {})", left.c, right.c),
                    T::Enum
                        if right.ty == NULL
                            || self.is_option(left.ty) && self.ast.get(n.c).kind == K::Null =>
                    {
                        format!("({}.tag == 0)", left.c)
                    }
                    T::Struct | T::Enum => {
                        let name = self.symbol("equals");
                        if let Some((function, env)) = self.method(left.ty, name)? {
                            let function = self.instance(function, env)?;
                            let (left, right) = (self.address(left), self.address(right));
                            format!("{function}({left}, {right})")
                        } else {
                            format!("({}.tag == {}.tag)", left.c, right.c)
                        }
                    }
                    _ => format!("({} == {})", left.c, right.c),
                };
                rvalue(format!("({not}{text})"), BOOL)
            }
            "<" | "<=" | ">" | ">=" => {
                let (left, right) = self.pair(n.b, n.c, None)?;
                if self.kind(left.ty) == T::Str {
                    return rvalue(
                        format!("(doom_rt_str_compare({}, {}) {op} 0)", left.c, right.c),
                        BOOL,
                    );
                }
                if self.kind(left.ty) == T::Enum {
                    return rvalue(format!("({}.tag {op} {}.tag)", left.c, right.c), BOOL);
                }
                if left.ty != right.ty {
                    let message = format!(
                        "cannot compare {} with {}",
                        self.describe(left.ty),
                        self.describe(right.ty)
                    );
                    return fail(n.start, message);
                }
                rvalue(format!("({} {op} {})", left.c, right.c), BOOL)
            }
            _ => {
                let (left, right) = if matches!(&op[..], "<<" | ">>") && !self.literal(n.c) {
                    let left = self.expr(n.b, want)?;
                    let right = self.expr(n.c, None)?;
                    (self.deref(left), self.deref(right))
                } else {
                    self.pair(n.b, n.c, want)?
                };
                if left.ty != right.ty && !matches!(&op[..], "<<" | ">>") {
                    let message = format!(
                        "operands differ: {} and {}",
                        self.describe(left.ty),
                        self.describe(right.ty)
                    );
                    return fail(n.start, message);
                }
                self.arithmetic(node, n.a, left, right)
            }
        }
    }

    fn member(&mut self, node: u32, n: Node, want: Option<Ty>) -> Res {
        let base = self.ast.get(n.a);
        if base.kind == K::Name && !self.locals.iter().any(|local| local.name == base.a) {
            match self.lookup(base.a) {
                Some(Entity::Module(module)) => match self.exports[module].get(&n.b) {
                    Some(&Entity::Global(global)) => return self.global(global),
                    _ => return fail(n.start, "unknown module member"),
                },
                Some(Entity::Type(decl)) if self.ast.get(decl).kind == K::Enum => {
                    let ty = self.enum_type(n.start, decl, want)?;
                    return self.construct(node, ty, n.b, &[]);
                }
                _ => {}
            }
        }
        let value = self.raw(n.a, None, None)?;
        self.project(node, value, n.b)
    }

    fn enum_type(&mut self, start: u32, decl: u32, want: Option<Ty>) -> Result<Ty, Error> {
        if self.ast.get(decl).b == 0 {
            return self.declared(decl, vec![]);
        }
        match want {
            Some(ty) if self.types[ty as usize].data == decl => Ok(ty),
            _ => fail(start, "enum value needs an expected type"),
        }
    }

    fn project(&mut self, node: u32, value: Val, name: u32) -> Res {
        let mut value = self.deref(value);
        while self.kind(value.ty) == T::Ptr {
            value = Val {
                c: format!("(*{})", value.c),
                ty: self.arg(value.ty, 0),
                place: true,
            };
        }
        let text = self.text(name).to_string();
        match self.kind(value.ty) {
            T::Str | T::Slice if text == "length" => {
                return Ok(Val {
                    c: format!("{}.len", value.c),
                    ty: USIZE,
                    place: false,
                });
            }
            T::Str | T::Slice if text == "pointer" => {
                let info = self.types[value.ty as usize].clone();
                let inner = info.args.first().copied().unwrap_or(U8);
                let ty = self.intern(T::Ptr, info.data, vec![inner]);
                let c = self.c_type(ty);
                return Ok(Val {
                    c: format!("(({c}){}.ptr)", value.c),
                    ty,
                    place: false,
                });
            }
            T::Array if text == "length" => {
                let length = self.types[value.ty as usize].data;
                return Ok(Val {
                    c: format!("((uintptr_t){length})"),
                    ty: USIZE,
                    place: false,
                });
            }
            T::Tuple => {
                let index: usize = text.parse().unwrap_or(99);
                if index < self.types[value.ty as usize].args.len() {
                    let ty = self.arg(value.ty, index);
                    return Ok(Val {
                        c: format!("{}.f{index}", value.c),
                        ty,
                        place: true,
                    });
                }
            }
            T::Struct => {
                let fields = self.fields(value.ty)?;
                if let Some(index) = fields.iter().position(|field| field.0 == name) {
                    return Ok(Val {
                        c: format!("{}.f{index}", value.c),
                        ty: fields[index].1,
                        place: true,
                    });
                }
            }
            _ => {}
        }
        let message = format!("{} has no field '{text}'", self.describe(value.ty));
        fail(self.ast.get(node).start, message)
    }

    fn slice_range(&mut self, node: u32, exclusive: bool) -> Res {
        let n = self.ast.get(node);
        let range = self.ast.get(n.b);
        let base = self.raw(n.a, None, None)?;
        let mut whole = base.clone();
        if exclusive && self.kind(base.ty) != T::Ref && self.kind(base.ty) != T::Slice {
            let ty = self.reference(base.ty, true);
            let c = self.address(base);
            whole = Val {
                c,
                ty,
                place: false,
            };
        }
        let base = match self.as_slice(whole.clone())? {
            Some(slice) => slice,
            None => {
                let value = self.deref(whole);
                if value.ty == STR {
                    value
                } else {
                    let ty = self.reference(value.ty, false);
                    let c = self.address(value);
                    self.coerce(
                        node,
                        Val {
                            c,
                            ty,
                            place: false,
                        },
                        Some(STR),
                    )?
                }
            }
        };
        let base = self.temp(base.ty, &base.c);
        let start = if range.a == 0 {
            "0".into()
        } else {
            self.expr(range.a, Some(USIZE))?.c
        };
        let start = self.temp(USIZE, &start);
        let end = if range.b == 0 {
            format!("{}.len", base.c)
        } else {
            self.expr(range.b, Some(USIZE))?.c
        };
        let end = format!("{end}{}", if range.c == 1 { " + 1" } else { "" });
        let place = self.location(node);
        let c = if base.ty == STR {
            format!("doom_rt_str_range({}, {}, {end}, {place})", base.c, start.c)
        } else {
            let element = self.arg(base.ty, 0);
            let element = self.c_type(element);
            format!(
                "doom_rt_slice_range({}, {}, {end}, sizeof({element}), {place})",
                base.c, start.c
            )
        };
        Ok(Val {
            c,
            ty: base.ty,
            place: false,
        })
    }

    fn index(&mut self, node: u32, n: Node) -> Res {
        if self.ast.get(n.b).kind == K::Range {
            return self.slice_range(node, false);
        }
        let base = self.raw(n.a, None, None)?;
        let base = self.deref(base);
        let place = self.location(node);
        match self.kind(base.ty) {
            T::Ptr => {
                let ty = self.arg(base.ty, 0);
                let index = self.expr(n.b, Some(USIZE))?;
                Ok(Val {
                    c: format!("{}[{}]", base.c, index.c),
                    ty,
                    place: true,
                })
            }
            T::Array => {
                let ty = self.arg(base.ty, 0);
                let length = self.types[base.ty as usize].data;
                let base = if base.place {
                    base
                } else {
                    self.temp(base.ty, &base.c)
                };
                let index = self.expr(n.b, Some(USIZE))?;
                Ok(Val {
                    c: format!(
                        "{}.at[doom_rt_index({}, {length}, {place})]",
                        base.c, index.c
                    ),
                    ty,
                    place: true,
                })
            }
            T::Slice | T::Str => {
                let ty = if base.ty == STR {
                    U8
                } else {
                    self.arg(base.ty, 0)
                };
                let base = if base.place {
                    base
                } else {
                    self.temp(base.ty, &base.c)
                };
                let c = self.c_type(ty);
                let index = self.expr(n.b, Some(USIZE))?;
                Ok(Val {
                    c: format!(
                        "(({c}*){0}.ptr)[doom_rt_index({1}, {0}.len, {place})]",
                        base.c, index.c
                    ),
                    ty,
                    place: true,
                })
            }
            _ => {
                let as_str = self.symbol("asStr");
                if self.method(base.ty, as_str)?.is_some() {
                    let text = self.method_call(node, base, as_str, &[], &[], None)?;
                    let index = self.expr(n.b, Some(USIZE))?;
                    return Ok(Val {
                        c: format!(
                            "{0}.ptr[doom_rt_index({1}, {0}.len, {place})]",
                            text.c, index.c
                        ),
                        ty: U8,
                        place: true,
                    });
                }
                let mut name = self.symbol("atMut");
                if self.method(base.ty, name)?.is_none() {
                    name = self.symbol("at");
                }
                let result = self.method_call(node, base, name, &[n.b], &[], None)?;
                Ok(self.deref(result))
            }
        }
    }

    // Calls

    /// Bind type parameters that occur in a type written in the current module.
    fn unify(&mut self, node: u32, actual: Ty, params: &[u32], env: &mut Env) -> Result<(), Error> {
        let n = self.ast.get(node);
        let info = self.types[actual as usize].clone();
        match n.kind {
            K::TyName => {
                if n.a == 0 && params.contains(&n.b) {
                    if !env.iter().any(|item| item.0 == n.b) {
                        env.push((n.b, actual));
                    }
                    return Ok(());
                }
                if let Some(decl) = self.type_entity(n)
                    && info.data == decl
                    && matches!(info.kind, T::Struct | T::Enum)
                {
                    for (item, &arg) in self.ast.list(n.c).into_iter().zip(&info.args) {
                        self.unify(item, arg, params, env)?;
                    }
                }
            }
            K::TyRef | K::TyPtr if matches!(info.kind, T::Ref | T::Ptr) => {
                self.unify(n.a, info.args[0], params, env)?;
            }
            K::TyArray if info.kind == T::Array => self.unify(n.a, info.args[0], params, env)?,
            K::TySlice => match info.kind {
                T::Slice | T::Array => self.unify(n.a, info.args[0], params, env)?,
                T::Ref => self.unify(node, info.args[0], params, env)?,
                T::Struct if !info.args.is_empty() => self.unify(n.a, info.args[0], params, env)?,
                _ => {}
            },
            K::TyOption if self.is_option(actual) => self.unify(n.a, info.args[0], params, env)?,
            K::TyOption => self.unify(n.a, actual, params, env)?,
            K::TyTuple if info.kind == T::Tuple => {
                for (item, &arg) in self.ast.list(n.a).into_iter().zip(&info.args) {
                    self.unify(item, arg, params, env)?;
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn matches_type(
        &mut self,
        node: u32,
        actual: Ty,
        params: &[u32],
    ) -> Result<Option<Env>, Error> {
        let n = self.ast.get(node);
        let info = self.types[actual as usize].clone();
        let shape = match n.kind {
            K::TyName if params.contains(&n.b) => true,
            K::TyName => match self.type_entity(n) {
                Some(decl) => matches!(info.kind, T::Struct | T::Enum) && info.data == decl,
                None => self.ty(node)? == actual,
            },
            K::TyRef => info.kind == T::Ref && info.data == n.b,
            K::TyPtr => info.kind == T::Ptr && info.data == n.b,
            K::TySlice => info.kind == T::Slice && info.data == n.b,
            K::TyOption => self.is_option(actual),
            _ => false,
        };
        if !shape {
            return Ok(None);
        }
        let mut env = Env::new();
        self.unify(node, actual, params, &mut env)?;
        let known = env.clone();
        let module = self.module;
        let complete = params.len() == env.len();
        let same = complete && self.within(module, known, |this| this.ty(node))? == actual;
        Ok(same.then_some(env))
    }

    /// Find a method declared on a type, by an extension, or as an interface default.
    fn method(&mut self, ty: Ty, name: u32) -> Result<Option<(u32, Env)>, Error> {
        let info = self.types[ty as usize].clone();
        if matches!(info.kind, T::Struct | T::Enum) {
            let node = self.ast.get(info.data);
            for method in self.ast.list(self.ast.word(node.d, 0)) {
                if self.ast.get(method).a == name {
                    return Ok(Some((method, self.decl_env(ty))));
                }
            }
        }
        for index in 0..self.extends.len() {
            let extend = self.extends[index];
            let node = self.ast.get(extend);
            let Some(method) = self
                .ast
                .list(node.c)
                .into_iter()
                .find(|&method| self.ast.get(method).a == name)
            else {
                continue;
            };
            let type_params = self.ast.list(node.b);
            if self.ast.get(node.a).kind == K::TyName
                && type_params
                    .iter()
                    .any(|&param| self.ast.get(param).a == self.ast.get(node.a).b)
            {
                let bound = self.ast.list(self.ast.get(type_params[0]).b)[0];
                let accepted = match self.text(self.ast.get(bound).b) {
                    "Integer" => self.is_int(ty),
                    "Float" => self.is_float(ty),
                    _ => false,
                };
                if !accepted {
                    continue;
                }
            }
            let params: Vec<u32> = type_params
                .iter()
                .map(|&param| self.ast.get(param).a)
                .collect();
            let module = self.owner[&extend];
            let found = self.within(module, Vec::new(), |this| {
                this.matches_type(node.a, ty, &params)
            })?;
            if let Some(mut env) = found {
                env.push((self.symbol("Self"), ty));
                return Ok(Some((method, env)));
            }
        }
        Ok(None)
    }

    fn call(&mut self, node: u32, n: Node, want: Option<Ty>) -> Res {
        let callee = self.ast.get(n.a);
        let args = self.ast.list(n.b);
        let mut explicit = Vec::new();
        for item in self.ast.list(n.c) {
            explicit.push(self.ty(item)?);
        }
        if callee.kind == K::Name {
            return match self.lookup(callee.a) {
                Some(Entity::Function(function)) => {
                    self.invoke(node, function, Vec::new(), None, &args, &explicit, want)
                }
                _ => match self.bare_variant(node, callee.a, &args, want)? {
                    Some(value) => Ok(value),
                    None => fail(
                        callee.start,
                        format!("unknown function '{}'", self.text(callee.a)),
                    ),
                },
            };
        }
        if callee.kind != K::Member {
            return fail(callee.start, "expression is not callable");
        }
        let base = self.ast.get(callee.a);
        let mut receiver = None;
        if base.kind == K::TypeExpr {
            receiver = Some(self.ty(base.a)?);
        } else if base.kind == K::Name && !self.locals.iter().any(|local| local.name == base.a) {
            if let Some(&(_, ty)) = self.env.iter().find(|item| item.0 == base.a) {
                receiver = Some(ty);
            }
            match self.lookup(base.a) {
                _ if receiver.is_some() => {}
                Some(Entity::Module(module)) => {
                    return match self.exports[module].get(&callee.b) {
                        Some(&Entity::Function(function)) => {
                            self.invoke(node, function, Vec::new(), None, &args, &explicit, want)
                        }
                        _ => fail(
                            callee.start,
                            format!("unknown function '{}'", self.text(callee.b)),
                        ),
                    };
                }
                Some(Entity::Type(decl)) => {
                    let shape = self.ast.get(decl);
                    let variants = if shape.kind == K::Enum {
                        self.ast.list(shape.c)
                    } else {
                        vec![]
                    };
                    if variants
                        .iter()
                        .any(|&variant| self.ast.get(variant).a == callee.b)
                    {
                        let ty = self.enum_type(n.start, decl, want)?;
                        return self.construct(node, ty, callee.b, &args);
                    }
                    if shape.b == 0 {
                        receiver = Some(self.declared(decl, vec![])?);
                    } else if let Some(ty) = want
                        && self.types[ty as usize].data == decl
                    {
                        receiver = Some(ty);
                    } else {
                        return fail(n.start, "generic type needs arguments");
                    }
                }
                _ => {
                    let name = self.text(base.a);
                    if let Some(index) = PRIMITIVES.iter().position(|item| item.1 == name) {
                        receiver = Some(index as Ty);
                    }
                }
            }
        }
        if let Some(ty) = receiver {
            if self.variant(ty, callee.b).is_some() {
                return self.construct(node, ty, callee.b, &args);
            }
            return match self.method(ty, callee.b)? {
                Some((function, env)) => {
                    self.invoke(node, function, env, None, &args, &explicit, want)
                }
                None => {
                    let message = format!(
                        "{} has no function '{}'",
                        self.describe(ty),
                        self.text(callee.b)
                    );
                    fail(callee.start, message)
                }
            };
        }
        let value = self.raw(callee.a, None, None)?;
        self.method_call(node, value, callee.b, &args, &explicit, want)
    }

    fn method_call(
        &mut self,
        node: u32,
        value: Val,
        name: u32,
        args: &[u32],
        explicit: &[Ty],
        want: Option<Ty>,
    ) -> Res {
        let mut value = value;
        loop {
            if let Some((function, env)) = self.method(value.ty, name)? {
                return self.invoke(node, function, env, Some(value), args, explicit, want);
            }
            if self.kind(value.ty) == T::Ref {
                value = Val {
                    c: format!("(*{})", value.c),
                    ty: self.arg(value.ty, 0),
                    place: true,
                };
                continue;
            }
            if let Some(slice) = self.as_slice(value.clone())?
                && slice.ty != value.ty
                && self.method(slice.ty, name)?.is_some()
            {
                value = slice;
                continue;
            }
            let as_str = self.symbol("asStr");
            if value.ty != STR
                && self.method(value.ty, as_str)?.is_some()
                && self.method(STR, name)?.is_some()
            {
                value = self.method_call(node, value, as_str, &[], &[], None)?;
                continue;
            }
            let message = format!(
                "{} has no method '{}'",
                self.describe(value.ty),
                self.text(name)
            );
            return fail(self.ast.get(node).start, message);
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn invoke(
        &mut self,
        node: u32,
        function: u32,
        mut env: Env,
        receiver: Option<Val>,
        args: &[u32],
        explicit: &[Ty],
        want: Option<Ty>,
    ) -> Res {
        let n = self.ast.get(function);
        let module = self.owner[&function];
        let type_params: Vec<u32> = self
            .ast
            .list(n.b)
            .iter()
            .map(|&param| self.ast.get(param).a)
            .collect();
        for (&param, &ty) in type_params.iter().zip(explicit) {
            env.push((param, ty));
        }
        let mut params = self.ast.list(n.c);
        let mut text = Vec::new();
        if let Some(value) = receiver {
            let param = self.ast.get(params.remove(0));
            let kind = self.ast.get(param.b).kind;
            text.push(if kind == K::TyRef && self.kind(value.ty) != T::Ref {
                self.address(value)
            } else {
                value.c
            });
        }
        if params.len() != args.len() {
            let message = format!("'{}' expects {} arguments", self.text(n.a), params.len());
            return fail(self.ast.get(node).start, message);
        }
        let known = |env: &Env, params: &[u32]| {
            params
                .iter()
                .all(|param| env.iter().any(|item| item.0 == *param))
        };
        let result = self.ast.word(n.d, 0);
        if !known(&env, &type_params) && args.is_empty()
            || self.ast.get(result).kind == K::TyName && args.is_empty()
        {
            if let Some(want) = want {
                self.within(module, env.clone(), |this| {
                    this.unify(result, want, &type_params, &mut env)
                })?;
            }
        }
        // Literals adopt types inferred from the other arguments.
        let mut order: Vec<usize> = (0..args.len()).collect();
        order.sort_by_key(|&index| self.literal(args[index]));
        let first = text.len();
        text.resize(first + args.len(), String::new());
        for index in order {
            let (param, arg) = (params[index], args[index]);
            let ty_node = self.ast.get(param).b;
            let ready = known(&env, &type_params) || {
                let scope = env.clone();
                self.within(module, scope, |this| this.ty(ty_node)).is_ok()
            };
            let value = if ready {
                let ty = self.within(module, env.clone(), |this| this.ty(ty_node))?;
                self.expr(arg, Some(ty))?
            } else {
                let value = self.expr(arg, None)?;
                let scope = env.clone();
                self.within(module, scope, |this| {
                    this.unify(ty_node, value.ty, &type_params, &mut env)
                })?;
                let ty = self.within(module, env.clone(), |this| this.ty(ty_node))?;
                self.coerce(arg, value, Some(ty))?
            };
            let simple = value.c.bytes().all(|byte| byte.is_ascii_alphanumeric());
            text[first + index] = if simple || value.ty == NEVER || self.literal(arg) {
                value.c
            } else {
                self.temp(value.ty, &value.c).c
            };
        }
        if !known(&env, &type_params)
            && let Some(want) = want
        {
            self.within(module, env.clone(), |this| {
                this.unify(result, want, &type_params, &mut env)
            })?;
        }
        if !known(&env, &type_params) {
            return fail(
                self.ast.get(node).start,
                format!("cannot infer type arguments of '{}'", self.text(n.a)),
            );
        }
        let result = self.within(module, env.clone(), |this| this.ty(result))?;
        if self.flags(function) & INTRINSIC != 0 {
            let types: Vec<Ty> = type_params
                .iter()
                .map(|param| env.iter().rev().find(|item| item.0 == *param).unwrap().1)
                .collect();
            return self.intrinsic(node, n.a, &types, text, result);
        }
        let name = self.instance(function, env)?;
        let call = format!("{name}({})", text.join(", "));
        if matches!(result, VOID | NEVER) {
            self.line(&format!("{call};"));
            return Ok(Val {
                c: "0".into(),
                ty: result,
                place: false,
            });
        }
        Ok(self.temp(result, &call))
    }

    fn intrinsic(
        &mut self,
        node: u32,
        name: u32,
        types: &[Ty],
        args: Vec<String>,
        result: Ty,
    ) -> Res {
        let name = self.text(name).to_string();
        let place = self.location(node);
        let element = types
            .first()
            .map(|&ty| self.field_type(ty))
            .unwrap_or_default();
        let target = if matches!(result, VOID | NEVER) {
            String::new()
        } else {
            self.c_type(result)
        };
        let text = match &name[..] {
            "sizeOf" => format!("((uintptr_t)sizeof({element}))"),
            "minValue" | "maxValue" => {
                let signed = !matches!(
                    self.kind(types[0]),
                    T::U8 | T::U16 | T::U32 | T::U64 | T::Usize
                );
                let max = if signed {
                    format!("((uint64_t)-1 >> (65 - 8 * sizeof({element})))")
                } else {
                    "(uint64_t)-1".into()
                };
                match (&name[..], signed) {
                    ("maxValue", _) => format!("(({element}){max})"),
                    (_, false) => format!("(({element})0)"),
                    _ => format!("(-({element}){max} - 1)"),
                }
            }
            "alignOf" => format!("((uintptr_t)_Alignof({element}))"),
            "needsDrop" => "false".into(),
            "typeName" => {
                let name = self.describe(types[0]);
                format!("DOOM_STR({}, {})", quoted(name.as_bytes()), name.len())
            }
            "panic" => {
                self.line(&format!("doom_rt_panic({}, {place});", args[0]));
                return Ok(Val {
                    c: "0".into(),
                    ty: NEVER,
                    place: false,
                });
            }
            "forget" | "dropInPlace" => {
                return Ok(Val {
                    c: "0".into(),
                    ty: VOID,
                    place: false,
                });
            }
            "pointerRead" => format!("(*{})", args[0]),
            "pointerWrite" => {
                self.line(&format!("*{} = {};", args[0], args[1]));
                return Ok(Val {
                    c: "0".into(),
                    ty: VOID,
                    place: false,
                });
            }
            "pointerAdd" => format!("({} + {})", args[0], args[1]),
            "sliceFrom" | "mutSliceFrom" => {
                format!("(doom_slice){{(void*){}, {}}}", args[0], args[1])
            }
            "strFrom" => format!("(doom_str){{{}, {}}}", args[0], args[1]),
            "truncate" => format!("(({target}){})", args[0]),
            "wrappingAdd" => format!(
                "(({target})((uint64_t){} + (uint64_t){}))",
                args[0], args[1]
            ),
            "wrappingSub" => format!(
                "(({target})((uint64_t){} - (uint64_t){}))",
                args[0], args[1]
            ),
            "wrappingMul" => format!(
                "(({target})((uint64_t){} * (uint64_t){}))",
                args[0], args[1]
            ),
            "addOverflow" => format!(
                "__builtin_add_overflow({}, {}, {})",
                args[0], args[1], args[2]
            ),
            "subOverflow" => format!(
                "__builtin_sub_overflow({}, {}, {})",
                args[0], args[1], args[2]
            ),
            "mulOverflow" => format!(
                "__builtin_mul_overflow({}, {}, {})",
                args[0], args[1], args[2]
            ),
            "bitCast" => {
                let out = self.declare(result);
                self.line(&format!(
                    "{{ {element} from = {}; __builtin_memcpy(&{}, &from, sizeof({element})); }}",
                    args[0], out.c
                ));
                return Ok(out);
            }
            _ => {
                return fail(
                    self.ast.get(node).start,
                    format!("unknown intrinsic '{name}'"),
                );
            }
        };
        Ok(Val {
            c: text,
            ty: result,
            place: false,
        })
    }

    // Patterns

    fn matching(&mut self, n: Node, want: Option<Ty>) -> Res {
        let value = self.expr(n.a, None)?;
        let borrowed = self.kind(value.ty) == T::Ref;
        let value = if value.place {
            value
        } else {
            self.temp(value.ty, &value.c)
        };
        let value = self.deref(value);
        let end = self.fresh();
        let saved = std::mem::take(&mut self.out);
        let mut result: Option<Val> = None;
        let mut ty = want;
        for arm in self.ast.list(n.b) {
            let arm = self.ast.get(arm);
            let depth = self.locals.len();
            let mut binds = Vec::new();
            let test = self.test(arm.a, &value, borrowed, &mut binds)?;
            self.line(&format!("if ({test}) {{"));
            for (name, value) in binds {
                let local = self.temp(value.ty, &value.c);
                self.locals.push(Local {
                    name,
                    c: local.c,
                    ty: value.ty,
                });
            }
            if arm.b != 0 {
                let guard = self.expr(arm.b, Some(BOOL))?;
                self.line(&format!("if ({}) {{", guard.c));
            }
            let body = if self.ast.get(arm.c).kind == K::Block {
                self.block_with(arm.c, ty)?
            } else {
                Some(self.expr(arm.c, ty)?)
            };
            if let Some(body) = body
                && !matches!(body.ty, VOID | NEVER)
            {
                if result.is_none() {
                    let name = format!("m{end}");
                    ty = Some(body.ty);
                    result = Some(Val {
                        c: name,
                        ty: body.ty,
                        place: true,
                    });
                }
                self.line(&format!("m{end} = {};", body.c));
            }
            self.line(&format!("goto L{end};"));
            if arm.b != 0 {
                self.line("}");
            }
            self.line("}");
            self.locals.truncate(depth);
        }
        self.line(&format!("doom_rt_unreachable();\nL{end}:;"));
        let text = std::mem::replace(&mut self.out, saved);
        if let Some(result) = &result {
            let c = self.c_type(result.ty);
            self.line(&format!("{c} {};", result.c));
        }
        self.line("{");
        self.out += &text;
        self.line("}");
        Ok(result.unwrap_or(Val {
            c: "0".into(),
            ty: VOID,
            place: false,
        }))
    }

    fn test(
        &mut self,
        node: u32,
        value: &Val,
        borrowed: bool,
        binds: &mut Vec<(u32, Val)>,
    ) -> Result<String, Error> {
        let n = self.ast.get(node);
        let variant = match n.kind {
            K::PatVariant => Some(n.b),
            K::PatBind => Some(n.a),
            _ => None,
        };
        if let Some(name) = variant {
            if let Some(index) = self.variant(value.ty, name) {
                let mut text = format!("{}.tag == {index}", value.c);
                let payload = self.payload(value.ty, index)?;
                for (field, item) in self.ast.list(n.c).into_iter().enumerate() {
                    if n.kind == K::PatBind {
                        break;
                    }
                    let inner = Val {
                        c: format!("{}.u.v{index}.f{field}", value.c),
                        ty: payload[field],
                        place: true,
                    };
                    let test = self.test(item, &inner, borrowed, binds)?;
                    if test != "true" {
                        text += &format!(" && {test}");
                    }
                }
                return Ok(text);
            }
            if n.kind == K::PatVariant {
                let message = format!(
                    "{} has no variant '{}'",
                    self.describe(value.ty),
                    self.text(name)
                );
                return fail(n.start, message);
            }
            let bound = if borrowed {
                let ty = self.reference(value.ty, false);
                Val {
                    c: format!("&{}", value.c),
                    ty,
                    place: false,
                }
            } else {
                value.clone()
            };
            binds.push((name, bound));
            return Ok("true".into());
        }
        match n.kind {
            K::PatWild => Ok("true".into()),
            K::PatLit => {
                let literal = self.ast.get(n.a);
                if literal.kind == K::Range {
                    let start = self.expr(literal.a, Some(value.ty))?;
                    let end = self.expr(literal.b, Some(value.ty))?;
                    let less = if literal.c == 1 { "<=" } else { "<" };
                    return Ok(format!(
                        "({0} >= {1} && {0} {less} {2})",
                        value.c, start.c, end.c
                    ));
                }
                if literal.kind == K::Null {
                    return Ok(format!("{}.tag == 0", value.c));
                }
                let literal = self.expr(n.a, Some(value.ty))?;
                Ok(if value.ty == STR {
                    format!("doom_rt_str_equal({}, {})", value.c, literal.c)
                } else {
                    format!("({} == {})", value.c, literal.c)
                })
            }
            K::PatOr => {
                let mut parts = Vec::new();
                for item in self.ast.list(n.a) {
                    parts.push(self.test(item, value, borrowed, binds)?);
                }
                Ok(format!("({})", parts.join(" || ")))
            }
            K::PatTuple => {
                let mut parts = vec!["true".to_string()];
                for (index, item) in self.ast.list(n.a).into_iter().enumerate() {
                    let inner = Val {
                        c: format!("{}.f{index}", value.c),
                        ty: self.arg(value.ty, index),
                        place: true,
                    };
                    parts.push(self.test(item, &inner, borrowed, binds)?);
                }
                Ok(parts.join(" && "))
            }
            _ => fail(n.start, "unsupported pattern"),
        }
    }
}
