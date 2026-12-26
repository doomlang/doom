use crate::{
    lexer::{Kind, Kind::*, Token, lex},
    source::{Diagnostic, Source, Span},
    syntax::{Abi, BindingType, ImportDecl, NodeId, NodeKind, Tree},
};

const MAX_DEPTH: u16 = 128;

pub fn parse(source: &Source) -> Result<Tree, Vec<Diagnostic>> {
    let mut tree = Tree::default();
    parse_into(source, &mut tree)?;
    Ok(tree)
}

pub(crate) fn parse_into(source: &Source, tree: &mut Tree) -> Result<(), Vec<Diagnostic>> {
    let tokens = lex(source).map_err(|error| vec![error])?;
    parse_tokens(source, tree, tokens)
}

pub(crate) fn parse_tokens(
    source: &Source,
    tree: &mut Tree,
    tokens: Vec<Token>,
) -> Result<(), Vec<Diagnostic>> {
    let mut parser = Parser {
        source,
        tokens,
        cursor: 0,
        tree,
    };
    let mut errors = Vec::new();
    while parser.current().kind != Eof {
        let start = parser.cursor;
        match parser.declaration() {
            Ok(()) => {}
            Err(error) => {
                errors.push(error);
                if errors.len() == 32 {
                    break;
                }
                if parser.cursor == start {
                    parser.bump();
                }
                while !matches!(
                    parser.current().kind,
                    Import | Export | Extern | Unsafe | Function | Struct | Eof
                ) {
                    parser.bump();
                }
            }
        }
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(errors)
    }
}

struct Parser<'s> {
    source: &'s Source,
    tokens: Vec<Token>,
    cursor: usize,
    tree: &'s mut Tree,
}

type ResultNode = Result<NodeId, Diagnostic>;

impl Parser<'_> {
    fn current(&self) -> Token {
        self.tokens[self.cursor]
    }

    fn bump(&mut self) -> Token {
        let token = self.current();
        if token.kind != Eof {
            self.cursor += 1;
        }
        token
    }

    fn take(&mut self, kind: Kind) -> Option<Span> {
        (self.current().kind == kind).then(|| self.bump().span)
    }

    fn expect(&mut self, kind: Kind, label: &str) -> Result<Span, Diagnostic> {
        self.take(kind)
            .ok_or_else(|| self.error(format!("expected {label}")))
    }

    fn error(&self, message: impl Into<String>) -> Diagnostic {
        let token = self.current();
        if matches!(token.kind, Reserved | Unsupported) {
            let lexeme = self.source.slice(token.span).unwrap();
            return Diagnostic::new(token.span, format!("unsupported syntax: {lexeme}"));
        }
        Diagnostic::new(token.span, message)
    }

    fn depth(&self, depth: u16) -> Result<(), Diagnostic> {
        if depth > MAX_DEPTH {
            return Err(self.error("syntax nesting limit exceeded"));
        }
        Ok(())
    }

    fn declaration(&mut self) -> Result<(), Diagnostic> {
        if self.take(Import).is_some() {
            return self.import();
        }
        let start = self.current().span;
        let exported = self.take(Export).is_some();
        if self.take(Struct).is_some() {
            return self.structure(start, exported);
        }
        let extern_c = self.take(Extern).is_some();
        if extern_c {
            let language = self.expect(StringLiteral, "\"C\"")?;
            if self.source.slice(language) != Some("\"C\"") {
                return Err(Diagnostic::new(language, "only the C ABI is supported"));
            }
            if !exported {
                self.expect(OpenBrace, "'{'")?;
                while self.current().kind != CloseBrace {
                    let function = self.function(self.current().span, Abi::CImport, true, false)?;
                    self.tree.functions.push(function);
                }
                self.bump();
                return Ok(());
            }
        }
        let is_unsafe = self.take(Unsafe).is_some();
        let abi = if extern_c { Abi::CExport } else { Abi::Doom };
        let function = self.function(start, abi, is_unsafe, exported)?;
        self.tree.functions.push(function);
        Ok(())
    }

    fn structure(&mut self, start: Span, exported: bool) -> Result<(), Diagnostic> {
        let name = self.expect(Ident, "struct name")?;
        self.expect(OpenBrace, "'{'")?;
        let mut fields = Vec::new();
        while self.current().kind != CloseBrace {
            let name = self.expect(Ident, "field name")?;
            self.expect(Colon, "':'")?;
            let ty = self.expect(Ident, "field type")?;
            let end = self.expect(Semicolon, "';'")?;
            fields.push(self.tree.push(
                name.through(end),
                NodeKind::Parameter {
                    name,
                    ty,
                    borrowed: false,
                    exclusive: false,
                },
            ));
        }
        let end = self.bump().span;
        let fields = self.tree.list(fields);
        let id = self.tree.push(
            start.through(end),
            NodeKind::Struct {
                name,
                fields,
                exported,
            },
        );
        self.tree.structs.push(id);
        Ok(())
    }

    fn construct(&mut self, start: Span, depth: u16) -> Result<(NodeId, u16), Diagnostic> {
        self.expect(OpenBrace, "'{'")?;
        let mut fields = Vec::new();
        let mut height = 1;
        while self.current().kind != CloseBrace {
            let name = self.expect(Ident, "field name")?;
            self.expect(Colon, "':'")?;
            let (value, value_height) = self.expression(0, depth + 1)?;
            height = height.max(value_height + 1);
            let end = self.tree.node(value).span;
            fields.push(
                self.tree
                    .push(name.through(end), NodeKind::FieldInit { name, value }),
            );
            if self.take(Comma).is_none() {
                break;
            }
        }
        let end = self.expect(CloseBrace, "'}'")?;
        let fields = self.tree.list(fields);
        Ok((
            self.tree
                .push(start.through(end), NodeKind::Construct(start, fields)),
            height,
        ))
    }

    fn import(&mut self) -> Result<(), Diagnostic> {
        self.expect(OpenBrace, "'{'")?;
        let mut names = vec![self.expect(Ident, "imported function name")?];
        while self.take(Comma).is_some() {
            names.push(self.expect(Ident, "imported function name")?);
        }
        self.expect(CloseBrace, "'}'")?;
        self.expect(From, "'from'")?;
        let path = self.expect(StringLiteral, "quoted module path")?;
        self.expect(Semicolon, "';'")?;
        self.tree.imports.push(ImportDecl { names, path });
        Ok(())
    }

    fn take_mut(&mut self) -> bool {
        let token = self.current();
        if token.kind == Ident && self.source.slice(token.span) == Some("mut") {
            self.bump();
            return true;
        }
        false
    }

    fn function(&mut self, start: Span, abi: Abi, is_unsafe: bool, exported: bool) -> ResultNode {
        let first_node = self.tree.nodes.len() as u32;
        self.expect(Function, "'function'")?;
        let name = self.expect(Ident, "function name")?;
        let generic = if self.take(Less).is_some() {
            let parameter = self.expect(Ident, "type parameter")?;
            self.expect(Greater, "'>' after type parameter")?;
            Some(parameter)
        } else {
            None
        };
        self.expect(OpenParen, "'('")?;
        let mut params = Vec::new();
        if self.current().kind != CloseParen {
            loop {
                let name = self.expect(Ident, "parameter name")?;
                self.expect(Colon, "':'")?;
                let borrowed = self.take(Amp).is_some();
                let exclusive = borrowed && self.take_mut();
                let ty = self.expect(Ident, "parameter type")?;
                params.push(self.tree.push(
                    name.through(ty),
                    NodeKind::Parameter {
                        name,
                        ty,
                        borrowed,
                        exclusive,
                    },
                ));
                if self.take(Comma).is_none() {
                    break;
                }
            }
        }
        self.expect(CloseParen, "')'")?;
        self.expect(Colon, "':'")?;
        let result = self.expect(Ident, "return type")?;
        let (body, end) = if abi == Abi::CImport {
            (None, self.expect(Semicolon, "';'")?)
        } else {
            let body = self.block(0)?;
            (Some(body), self.tree.node(body).span)
        };
        let params = self.tree.list(params);
        let id = self.tree.push(
            start.through(end),
            NodeKind::Function {
                first_node,
                name,
                params,
                result,
                body,
                abi,
                is_unsafe,
                exported,
            },
        );
        if let Some(parameter) = generic {
            self.tree.generic_parameters.insert(id, parameter);
        }
        Ok(id)
    }

    fn block(&mut self, depth: u16) -> ResultNode {
        self.depth(depth)?;
        let start = self.expect(OpenBrace, "'{'")?;
        let mut statements = Vec::new();
        while !matches!(self.current().kind, CloseBrace | Eof) {
            statements.push(self.statement(depth)?);
        }
        let end = self.expect(CloseBrace, "'}'")?;
        let statements = self.tree.list(statements);
        Ok(self
            .tree
            .push(start.through(end), NodeKind::Block(statements)))
    }

    fn statement(&mut self, depth: u16) -> ResultNode {
        let start = self.current();
        let kind = match start.kind {
            OpenBrace => return self.block(depth + 1),
            If => return self.conditional(depth + 1),
            Break | Continue => {
                self.bump();
                if start.kind == Break {
                    NodeKind::Break
                } else {
                    NodeKind::Continue
                }
            }
            While => {
                self.bump();
                self.expect(OpenParen, "'('")?;
                let condition = self.expression(0, 0)?.0;
                self.expect(CloseParen, "')'")?;
                let body = self.block(depth + 1)?;
                return Ok(self.tree.push(
                    start.span.through(self.tree.node(body).span),
                    NodeKind::While { condition, body },
                ));
            }
            Let | Const => {
                self.bump();
                let name = self.expect(Ident, "binding name")?;
                let ty = self
                    .take(Colon)
                    .map(|_| {
                        if self.take(OpenBracket).is_some() {
                            self.expect(CloseBracket, "']'")?;
                            self.expect(Ident, "slice element type")
                                .map(BindingType::Slice)
                        } else {
                            self.expect(Ident, "binding type").map(BindingType::Named)
                        }
                    })
                    .transpose()?;
                self.expect(Equal, "'='")?;
                let init = self.expression(0, 0)?.0;
                NodeKind::Binding {
                    name,
                    ty,
                    init,
                    mutable: start.kind == Let,
                }
            }
            Return => {
                self.bump();
                let value = if self.current().kind == Semicolon {
                    None
                } else {
                    Some(self.expression(0, 0)?.0)
                };
                NodeKind::Return(value)
            }
            _ => NodeKind::Expression(self.expression(0, 0)?.0),
        };
        let end = self.expect(Semicolon, "';'")?;
        Ok(self.tree.push(start.span.through(end), kind))
    }

    fn conditional(&mut self, depth: u16) -> ResultNode {
        self.depth(depth)?;
        let start = self.expect(If, "'if'")?;
        self.expect(OpenParen, "'('")?;
        let condition = self.expression(0, 0)?.0;
        self.expect(CloseParen, "')'")?;
        let yes = self.block(depth)?;
        let no = if self.take(Else).is_some() {
            Some(if self.current().kind == If {
                self.conditional(depth + 1)?
            } else {
                self.block(depth)?
            })
        } else {
            None
        };
        let end = self.tree.node(no.unwrap_or(yes)).span;
        Ok(self
            .tree
            .push(start.through(end), NodeKind::If { condition, yes, no }))
    }

    fn array(&mut self, depth: u16) -> Result<(NodeId, u16), Diagnostic> {
        let start = self.bump().span;
        let mut elements = Vec::new();
        let mut height = 1;
        while self.current().kind != CloseBracket {
            let (value, value_height) = self.expression(0, depth + 1)?;
            height = height.max(value_height + 1);
            elements.push(value);
            if self.take(Comma).is_none() {
                break;
            }
        }
        let end = self.expect(CloseBracket, "']'")?;
        let elements = self.tree.list(elements);
        Ok((
            self.tree
                .push(start.through(end), NodeKind::Array(elements)),
            height,
        ))
    }

    fn expression(&mut self, min: u8, depth: u16) -> Result<(NodeId, u16), Diagnostic> {
        self.depth(depth)?;
        let start = self.current();
        let (mut lhs, mut height) = match start.kind {
            OpenBracket => self.array(depth)?,
            Ident
                if self
                    .tokens
                    .get(self.cursor + 1)
                    .is_some_and(|token| token.kind == OpenBrace) =>
            {
                self.bump();
                self.construct(start.span, depth)?
            }
            Int | True | False | Ident | StringLiteral => {
                self.bump();
                let kind = match start.kind {
                    Int => {
                        NodeKind::Integer(self.source.slice(start.span).unwrap().parse().unwrap())
                    }
                    True | False => NodeKind::Boolean(start.kind == True),
                    StringLiteral => NodeKind::StringLiteral,
                    _ => NodeKind::Name,
                };
                (self.tree.push(start.span, kind), 1)
            }
            Amp => {
                self.bump();
                let exclusive = self.take_mut();
                let (target, height) = self.expression(10, depth + 1)?;
                (
                    self.tree.push(
                        start.span.through(self.tree.node(target).span),
                        NodeKind::Borrow { target, exclusive },
                    ),
                    height + 1,
                )
            }
            Minus | Bang => {
                self.bump();
                let (rhs, height) = self.expression(10, depth + 1)?;
                (
                    self.tree.push(
                        start.span.through(self.tree.node(rhs).span),
                        NodeKind::Unary(start.kind, rhs),
                    ),
                    height + 1,
                )
            }
            OpenParen => {
                self.bump();
                let grouped = self.expression(0, depth + 1)?;
                self.expect(CloseParen, "')'")?;
                grouped
            }
            _ => return Err(self.error("expected expression")),
        };
        loop {
            let generic_call = matches!(self.tree.node(lhs).kind, NodeKind::Name)
                && self
                    .tokens
                    .get(self.cursor..self.cursor + 4)
                    .is_some_and(|tokens| {
                        tokens
                            .iter()
                            .map(|token| token.kind)
                            .eq([Less, Ident, Greater, OpenParen])
                    });
            let op = if generic_call {
                OpenParen
            } else {
                self.current().kind
            };
            let (left, right) = match op {
                Equal => (1, 1),
                OrOr => (2, 3),
                AndAnd => (3, 4),
                EqualEqual | BangEqual => (4, 5),
                Less | LessEqual | Greater | GreaterEqual => (5, 6),
                Plus | Minus => (6, 7),
                Star | Slash | Percent => (7, 8),
                As => (8, 9),
                OpenParen | Dot | OpenBracket => (11, 12),
                _ => break,
            };
            if left < min {
                break;
            }
            let type_argument = if generic_call {
                let span = self.tokens[self.cursor + 1].span;
                self.cursor += 3;
                Some(span)
            } else {
                None
            };
            self.bump();
            let (end, kind) = match op {
                OpenBracket => {
                    let (index, index_height) = self.expression(0, depth + 1)?;
                    height = height.max(index_height);
                    let end = self.expect(CloseBracket, "']'")?;
                    (end, NodeKind::Index(lhs, index))
                }
                Dot => {
                    let field = self.expect(Ident, "field name")?;
                    (field, NodeKind::Member(lhs, field))
                }
                As => {
                    let ty = self.expect(Ident, "cast type")?;
                    (ty, NodeKind::Cast(lhs, ty))
                }
                OpenParen => {
                    let mut args = Vec::new();
                    if self.current().kind != CloseParen {
                        loop {
                            let (arg, arg_height) = self.expression(0, depth + 1)?;
                            height = height.max(arg_height);
                            args.push(arg);
                            if self.take(Comma).is_none() {
                                break;
                            }
                        }
                    }
                    let end = self.expect(CloseParen, "')'")?;
                    (end, NodeKind::Call(lhs, self.tree.list(args)))
                }
                _ => {
                    let (rhs, rhs_height) = self.expression(right, depth + 1)?;
                    height = height.max(rhs_height);
                    (self.tree.node(rhs).span, NodeKind::Binary(op, lhs, rhs))
                }
            };
            height += 1;
            self.depth(height)?;
            lhs = self.tree.push(start.span.through(end), kind);
            if let Some(argument) = type_argument {
                self.tree.type_arguments.insert(lhs, argument);
            }
        }
        Ok((lhs, height))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Sources;
    use std::path::Path;

    fn parse_text(text: &str) -> Result<Tree, Vec<Diagnostic>> {
        parse(
            Sources::default()
                .add(Path::new("parser.dm"), text.into())
                .unwrap(),
        )
    }

    #[test]
    fn snapshots_precedence() {
        let tree = parse_text("function main(): i32 { return 1 + 2 * 3 as i32; }").unwrap();
        let nodes: Vec<_> = tree
            .nodes
            .iter()
            .map(|node| format!("{:?}", node.kind))
            .collect();
        assert_eq!(
            &nodes[..6],
            [
                "Integer(1)",
                "Integer(2)",
                "Integer(3)",
                "Cast(NodeId(2), Span { file: FileId(0), start: 43, end: 46 })",
                "Binary(Star, NodeId(1), NodeId(3))",
                "Binary(Plus, NodeId(0), NodeId(4))"
            ]
        );
    }

    #[test]
    fn recovers_at_next_function() {
        let errors =
            parse_text("function a(): i32 { return 1 } function b(): i32 { return ;").unwrap_err();
        assert_eq!(errors.len(), 2);
        assert!(errors[0].message.contains("';'"));
        assert!(errors[1].message.contains("'}'"));
    }

    #[test]
    fn bounds_expression_depth() {
        let input = format!("function f(): i32 {{ return 1{}; }}", "+1".repeat(200));
        assert!(
            parse_text(&input).unwrap_err()[0]
                .message
                .contains("nesting limit")
        );
    }
}
