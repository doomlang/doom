//! Typed register IR with explicit branches and source spans.

use crate::{
    lexer::Kind::{self, *},
    semantic::{Checked, Resolution, Type},
    source::Span,
    syntax::{Abi, NodeId, NodeKind},
};

pub(crate) type Register = u32;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Value {
    I32(i32),
    I64(i64),
    Bool(bool),
}

impl Value {
    pub(crate) fn ty(self) -> Type {
        match self {
            Self::I32(_) => Type::I32,
            Self::I64(_) => Type::I64,
            Self::Bool(_) => Type::Bool,
        }
    }
}

#[derive(Clone, Debug)]
pub(crate) enum Op {
    Load(Register, Value),
    Copy(Register, Register),
    Unary(Register, Kind, Register),
    Binary(Register, Kind, Register, Register),
    Cast(Register, Register),
    Call(Option<Register>, u32, Vec<Register>),
    Branch {
        test: Register,
        when: bool,
        target: u32,
    },
    Jump(u32),
    Return(Option<Register>),
}

#[derive(Clone, Debug)]
pub(crate) struct Instruction {
    pub span: Span,
    pub op: Op,
}

#[derive(Debug)]
pub(crate) struct Function {
    pub name: String,
    pub abi: Abi,
    pub registers: Vec<Type>,
    pub params: usize,
    pub result: Type,
    pub code: Vec<Instruction>,
}

#[derive(Debug)]
pub struct Program {
    pub(crate) functions: Vec<Function>,
    pub(crate) entry: Option<u32>,
}

impl Program {
    pub fn dump(&self) -> String {
        use std::fmt::Write;
        let mut output = String::new();
        for (index, function) in self.functions.iter().enumerate() {
            writeln!(
                output,
                "function {index} {}({:?}): {:?}",
                function.name,
                &function.registers[..function.params],
                function.result
            )
            .unwrap();
            if function.abi != Abi::Doom {
                writeln!(output, "  ABI {:?}", function.abi).unwrap();
            }
            writeln!(output, "  registers {:?}", function.registers).unwrap();
            for (pc, instruction) in function.code.iter().enumerate() {
                match instruction.op {
                    Op::Branch { test, when, target } => {
                        write!(output, "  {pc:04} Branch {test} {when} {target}").unwrap();
                    }
                    _ => write!(output, "  {pc:04} {:?}", instruction.op).unwrap(),
                }
                writeln!(
                    output,
                    " @{}:{}..{}",
                    instruction.span.file.0, instruction.span.start, instruction.span.end
                )
                .unwrap();
            }
        }
        output
    }
}

pub fn lower(checked: &Checked) -> Program {
    let functions = checked
        .functions
        .iter()
        .map(|function| {
            let mut lower = Lower {
                checked,
                function: Function {
                    name: function.name.clone(),
                    abi: function.abi,
                    registers: function.locals.clone(),
                    params: function.params.len(),
                    result: function.result,
                    code: Vec::new(),
                },
            };
            if let Some(body) = function.body
                && !lower.statement(body)
            {
                lower.emit(body, Op::Return(None));
            }
            lower.function
        })
        .collect();
    Program {
        functions,
        entry: checked.entry,
    }
}

struct Lower<'a> {
    checked: &'a Checked,
    function: Function,
}

impl Lower<'_> {
    fn register(&mut self, ty: Type) -> Register {
        let register = self.function.registers.len() as Register;
        self.function.registers.push(ty);
        register
    }

    fn emit(&mut self, id: NodeId, op: Op) -> usize {
        let index = self.function.code.len();
        self.function.code.push(Instruction {
            span: self.checked.tree.node(id).span,
            op,
        });
        index
    }

    fn patch(&mut self, index: usize) {
        let destination = self.function.code.len() as u32;
        match &mut self.function.code[index].op {
            Op::Branch { target, .. } | Op::Jump(target) => *target = destination,
            _ => unreachable!(),
        }
    }

    fn statement(&mut self, id: NodeId) -> bool {
        let tree = &self.checked.tree;
        match &tree.node(id).kind {
            NodeKind::Block(children) => {
                for &child in tree.children(children) {
                    if self.statement(child) {
                        return true;
                    }
                }
            }
            NodeKind::Binding { init, .. } => {
                let value = self.value(*init);
                let Resolution::Local(slot) = self.checked.info[id.0 as usize].resolution else {
                    unreachable!()
                };
                self.emit(id, Op::Copy(slot, value));
            }
            NodeKind::If { condition, yes, no } => {
                let test = self.value(*condition);
                let branch = self.emit(
                    id,
                    Op::Branch {
                        test,
                        when: false,
                        target: 0,
                    },
                );
                let yes_returns = self.statement(*yes);
                if let Some(no) = no {
                    let end = (!yes_returns).then(|| self.emit(id, Op::Jump(0)));
                    self.patch(branch);
                    let no_returns = self.statement(*no);
                    if let Some(end) = end {
                        self.patch(end);
                    }
                    return yes_returns && no_returns;
                }
                self.patch(branch);
            }
            NodeKind::While { condition, body } => {
                let header = self.function.code.len() as u32;
                let test = self.value(*condition);
                let branch = self.emit(
                    id,
                    Op::Branch {
                        test,
                        when: false,
                        target: 0,
                    },
                );
                if !self.statement(*body) {
                    self.emit(id, Op::Jump(header));
                }
                self.patch(branch);
            }
            NodeKind::Return(value) => {
                let value = value.map(|child| self.value(child));
                self.emit(id, Op::Return(value));
                return true;
            }
            NodeKind::Expression(child) => {
                self.expression(*child);
            }
            _ => unreachable!(),
        }
        false
    }

    fn value(&mut self, id: NodeId) -> Register {
        self.expression(id).expect("checked value expression")
    }

    fn expression(&mut self, id: NodeId) -> Option<Register> {
        let info = self.checked.info[id.0 as usize];
        if let Resolution::Integer(value) = info.resolution {
            let dest = self.register(info.ty);
            let value = match info.ty {
                Type::I32 => Value::I32(i32::try_from(value).unwrap()),
                Type::I64 => Value::I64(value),
                _ => unreachable!(),
            };
            self.emit(id, Op::Load(dest, value));
            return Some(dest);
        }
        let tree = &self.checked.tree;
        let dest = (info.ty != Type::Void).then(|| self.register(info.ty));
        let op = match &tree.node(id).kind {
            NodeKind::Boolean(value) => Op::Load(dest.unwrap(), Value::Bool(*value)),
            NodeKind::Name => {
                let Resolution::Local(slot) = info.resolution else {
                    unreachable!()
                };
                Op::Copy(dest.unwrap(), slot)
            }
            NodeKind::Unary(operator, child) => {
                Op::Unary(dest.unwrap(), *operator, self.value(*child))
            }
            NodeKind::Binary(Equal, _, rhs) => {
                let Resolution::Local(slot) = info.resolution else {
                    unreachable!()
                };
                let source = self.value(*rhs);
                self.emit(id, Op::Copy(slot, source));
                Op::Copy(dest.unwrap(), source)
            }
            NodeKind::Binary(operator @ (AndAnd | OrOr), lhs, rhs) => {
                let dest = dest.unwrap();
                let left = self.value(*lhs);
                self.emit(id, Op::Copy(dest, left));
                let branch = self.emit(
                    id,
                    Op::Branch {
                        test: left,
                        when: *operator == OrOr,
                        target: 0,
                    },
                );
                let right = self.value(*rhs);
                self.emit(id, Op::Copy(dest, right));
                self.patch(branch);
                return Some(dest);
            }
            NodeKind::Binary(operator, lhs, rhs) => {
                Op::Binary(dest.unwrap(), *operator, self.value(*lhs), self.value(*rhs))
            }
            NodeKind::Cast(child, _) => Op::Cast(dest.unwrap(), self.value(*child)),
            NodeKind::Call(_, args) => {
                let Resolution::Function(function) = info.resolution else {
                    unreachable!()
                };
                let args = tree
                    .children(args)
                    .iter()
                    .map(|&arg| self.value(arg))
                    .collect();
                Op::Call(dest, function, args)
            }
            _ => unreachable!(),
        };
        self.emit(id, op);
        dest
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{semantic::check, source::Sources};
    use std::path::Path;

    #[test]
    fn lowers_fibonacci_to_typed_calls_and_branches() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("fibonacci.dm"),
                include_str!("../../../examples/fibonacci.dm").into(),
            )
            .unwrap();
        let program = lower(&check(source).unwrap());
        let dump = program.dump();
        assert!(dump.contains("function 0 fibonacci([I64]): I64"));
        assert!(dump.contains("Branch"));
        assert!(dump.contains("Call(Some("));
        assert!(dump.contains("Cast"));
    }
}
