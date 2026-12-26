#![forbid(unsafe_code)]

pub mod bytecode;
mod c_abi;
mod cache;
pub mod driver;
mod formatter;
#[cfg(feature = "gpu")]
mod gpu;
#[cfg(feature = "gpu")]
mod gpu_schedule;
pub mod ir;
mod language_server;
pub mod lexer;
#[cfg(feature = "native")]
mod llvm;
#[cfg(feature = "native")]
pub mod native;
mod package;
pub mod parser;
pub mod project;
mod registry;
pub mod semantic;
pub mod source;
#[cfg(any(feature = "native", test))]
mod ssa;
pub mod syntax;
pub mod verify;
pub mod vm;
