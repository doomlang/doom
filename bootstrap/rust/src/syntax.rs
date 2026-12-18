use std::{collections::HashMap, ops::Range};

use crate::{lexer::Kind, source::Span};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct NodeId(pub(crate) u32);

#[derive(Debug)]
pub struct Node {
    pub span: Span,
    pub kind: NodeKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Abi {
    Doom,
    CImport,
    CExport,
}

#[derive(Clone, Copy, Debug)]
pub enum BindingType {
    Named(Span),
    Slice(Span),
}

#[derive(Debug)]
pub enum NodeKind {
    Function {
        first_node: u32,
        name: Span,
        params: Range<u32>,
        result: Span,
        body: Option<NodeId>,
        abi: Abi,
        is_unsafe: bool,
        exported: bool,
    },
    Struct {
        name: Span,
        fields: Range<u32>,
        exported: bool,
    },
    FieldInit {
        name: Span,
        value: NodeId,
    },
    Construct(Span, Range<u32>),
    Member(NodeId, Span),
    Array(Range<u32>),
    Index(NodeId, NodeId),
    Parameter {
        name: Span,
        ty: Span,
        borrowed: bool,
        exclusive: bool,
    },
    Block(Range<u32>),
    Binding {
        name: Span,
        ty: Option<BindingType>,
        init: NodeId,
        mutable: bool,
    },
    Return(Option<NodeId>),
    If {
        condition: NodeId,
        yes: NodeId,
        no: Option<NodeId>,
    },
    Break,
    Continue,
    While {
        condition: NodeId,
        body: NodeId,
    },
    Expression(NodeId),
    Name,
    Integer(u64),
    Boolean(bool),
    StringLiteral,
    Unary(Kind, NodeId),
    Borrow {
        target: NodeId,
        exclusive: bool,
    },
    Binary(Kind, NodeId, NodeId),
    Cast(NodeId, Span),
    Call(NodeId, Range<u32>),
}

#[derive(Clone, Debug)]
pub(crate) struct ImportDecl {
    pub names: Vec<Span>,
    pub path: Span,
}

#[derive(Debug, Default)]
pub struct Tree {
    pub(crate) nodes: Vec<Node>,
    pub(crate) children: Vec<NodeId>,
    pub(crate) functions: Vec<NodeId>,
    pub(crate) structs: Vec<NodeId>,
    pub(crate) generic_parameters: HashMap<NodeId, Span>,
    pub(crate) type_arguments: HashMap<NodeId, Span>,
    pub(crate) imports: Vec<ImportDecl>,
}

impl Tree {
    pub fn functions(&self) -> &[NodeId] {
        &self.functions
    }

    pub fn children(&self, range: &Range<u32>) -> &[NodeId] {
        &self.children[range.start as usize..range.end as usize]
    }

    pub fn node(&self, id: NodeId) -> &Node {
        &self.nodes[id.0 as usize]
    }

    pub(crate) fn push(&mut self, span: Span, kind: NodeKind) -> NodeId {
        // The project source cap bounds the number of tokens and nodes below u32::MAX.
        let id = NodeId(self.nodes.len() as u32);
        self.nodes.push(Node { span, kind });
        id
    }

    pub(crate) fn list(&mut self, nodes: Vec<NodeId>) -> Range<u32> {
        let start = self.children.len() as u32;
        self.children.extend(nodes);
        start..self.children.len() as u32
    }
}
