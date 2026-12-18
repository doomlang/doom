//! Block-local SSA for verified register programs. Opaque operations start a
//! new region, so neither definitions nor checked expressions cross effects.
use std::collections::HashMap;

use crate::{
    ir::{self, Op, Program, Register, Value},
    lexer::Kind,
    verify::verify,
};

#[derive(Clone, Copy, Eq, PartialEq, Hash)]
enum Expression {
    Unary(Kind, usize),
    Binary(Kind, usize, usize),
}

#[derive(Clone, Copy)]
struct Definition {
    id: usize,
    constant: Option<Value>,
}

#[derive(Default)]
struct Region {
    next_id: usize,
    bindings: HashMap<Register, Definition>,
    expressions: HashMap<Expression, (Register, Definition)>,
}

impl Region {
    fn define(&mut self, constant: Option<Value>) -> Definition {
        let id = self.next_id;
        self.next_id += 1;
        Definition { id, constant }
    }

    fn read(&mut self, reg: Register) -> Definition {
        if let Some(&definition) = self.bindings.get(&reg) {
            return definition;
        }
        let definition = self.define(None);
        self.bindings.insert(reg, definition);
        definition
    }

    fn compute(
        &mut self,
        dest: Register,
        operation: &Op,
        expr: Expression,
        folded: Option<Value>,
    ) -> Op {
        let (definition, replacement) = if let Some(value) = folded {
            (self.define(Some(value)), Op::Load(dest, value))
        } else if let Some(&(source, previous)) = self.expressions.get(&expr)
            && self
                .bindings
                .get(&source)
                .is_some_and(|binding| binding.id == previous.id)
        {
            (previous, Op::Copy(dest, source))
        } else {
            (self.define(None), operation.clone())
        };
        self.bindings.insert(dest, definition);
        self.expressions.insert(expr, (dest, definition));
        replacement
    }

    fn optimize(&mut self, operation: &Op) -> Option<Op> {
        match *operation {
            Op::Load(dest, value) => {
                let definition = self.define(Some(value));
                self.bindings.insert(dest, definition);
            }
            Op::Copy(dest, source) => {
                let definition = self.read(source);
                self.bindings.insert(dest, definition);
                return definition.constant.map(|value| Op::Load(dest, value));
            }
            Op::Unary(dest, kind, operand) => {
                let operand = self.read(operand);
                let folded = operand
                    .constant
                    .and_then(|value| ir::unary(kind, value).ok());
                return Some(self.compute(
                    dest,
                    operation,
                    Expression::Unary(kind, operand.id),
                    folded,
                ));
            }
            Op::Binary(dest, kind, lhs, rhs) => {
                let lhs = self.read(lhs);
                let rhs = self.read(rhs);
                let folded = lhs
                    .constant
                    .zip(rhs.constant)
                    .and_then(|(lhs, rhs)| ir::binary(kind, lhs, rhs).ok());
                return Some(self.compute(
                    dest,
                    operation,
                    Expression::Binary(kind, lhs.id, rhs.id),
                    folded,
                ));
            }
            _ => self.clear(),
        }
        None
    }

    fn clear(&mut self) {
        self.next_id = 0;
        self.bindings.clear();
        self.expressions.clear();
    }
}

pub(crate) fn optimize(program: &mut Program) -> Result<(), String> {
    verify(program)?;
    for function in &mut program.functions {
        let mut targets = vec![false; function.code.len()];
        for instruction in &function.code {
            if let Op::Jump(target) | Op::Branch { target, .. } = instruction.op {
                targets[target as usize] = true;
            }
        }
        let mut region = Region::default();
        for (instruction, target) in function.code.iter_mut().zip(targets) {
            if target {
                region.clear();
            }
            if let Some(replacement) = region.optimize(&instruction.op) {
                instruction.op = replacement;
            }
        }
    }
    verify(program)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{semantic, source::Sources, vm};
    use std::path::Path;

    #[test]
    fn folds_constants_and_reuses_dominating_checked_values() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("optimize.dm"),
                "
            function twice(x: i32): i32 { return (x + x) + (x + x); }
            function main(): i32 {
                if (twice(10) == 40) { return 7 * 8 - 1; }
                return 1 / 0;
            }"
                .into(),
            )
            .unwrap();
        let mut program = ir::lower(&semantic::check(source).unwrap());
        optimize(&mut program).unwrap();
        let listing = program.dump();
        assert_eq!(listing.matches("Plus").count(), 2, "{listing}");
        assert!(listing.contains("I32(55)"), "{listing}");
        assert!(listing.contains("Slash"), "{listing}");
        assert_eq!(vm::run(&program).unwrap(), 55);
    }
}
