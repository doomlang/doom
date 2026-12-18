#![forbid(unsafe_code)]

pub mod bytecode;
pub mod driver;
pub mod ir;
pub mod lexer;
#[cfg(feature = "native")]
pub mod native;
pub mod parser;
pub mod project;
pub mod semantic;
pub mod source;
pub mod syntax;
pub mod verify;
pub mod vm;
