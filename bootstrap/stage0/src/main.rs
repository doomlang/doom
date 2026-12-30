//! Translate a DOOM project to one C11 file. This tool exists to build the
//! DOOM-written compiler, so it assumes that its input already type checks.

mod ast;
mod emit;
mod lexer;
mod parser;

use std::{collections::HashMap, path::PathBuf, process::exit};

pub struct Module {
    pub path: String,
    pub text: String,
    pub base: u32,
    pub items: Vec<u32>,
    /// Import node to module index.
    pub links: HashMap<u32, usize>,
}

fn locate(modules: &[Module], pos: u32) -> String {
    let module = modules.iter().rev().find(|module| module.base <= pos);
    let Some(module) = module else {
        return "?".into();
    };
    let at = (pos - module.base) as usize;
    let before = &module.text.as_bytes()[..at.min(module.text.len())];
    let line = before.iter().filter(|&&byte| byte == b'\n').count() + 1;
    let column = before
        .iter()
        .rev()
        .take_while(|&&byte| byte != b'\n')
        .count()
        + 1;
    format!("{}:{line}:{column}", module.path)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [input, std_dir, output] = &args[..] else {
        eprintln!("usage: doom-stage0 INPUT.dm STD_DIR OUTPUT.c");
        exit(2);
    };
    let mut symbols = lexer::Symbols::default();
    symbols.add(b"");
    let mut ast = ast::Ast::new();
    let mut modules: Vec<Module> = Vec::new();
    let prelude = format!("{std_dir}/prelude.dm");
    let mut queue = vec![PathBuf::from(&prelude), PathBuf::from(input)];
    let mut known: HashMap<PathBuf, usize> = HashMap::new();
    let mut base = 1;
    let mut next = 0;
    while next < queue.len() {
        let path = queue[next].clone();
        let text = std::fs::read_to_string(&path).unwrap_or_else(|error| {
            eprintln!("{}: {error}", path.display());
            exit(1);
        });
        known.insert(path.clone(), next);
        modules.push(Module {
            path: path.display().to_string(),
            text,
            base,
            items: Vec::new(),
            links: HashMap::new(),
        });
        let module = &modules[next];
        let parsed = lexer::lex(module.text.as_bytes(), base, &mut symbols).and_then(|tokens| {
            parser::Parser {
                ast: &mut ast,
                symbols: &mut symbols,
                tokens,
                at: 0,
            }
            .module()
        });
        let items = parsed.unwrap_or_else(|error| {
            eprintln!("{}: error: {}", locate(&modules, error.pos), error.message);
            exit(1);
        });
        base += modules[next].text.len() as u32 + 1;
        for &item in &items {
            let node = ast.get(item);
            if node.kind != ast::K::Import {
                continue;
            }
            let specifier = symbols.text(node.a);
            let mut target = match specifier.strip_prefix("std/") {
                Some(name) => PathBuf::from(std_dir).join(name),
                None => path.parent().unwrap().join(specifier),
            };
            if target.extension().is_none() {
                target.set_extension("dm");
            }
            let mut clean = PathBuf::new();
            for part in target.components() {
                match part {
                    std::path::Component::CurDir => {}
                    std::path::Component::ParentDir if clean.file_name().is_some() => {
                        clean.pop();
                    }
                    part => clean.push(part),
                }
            }
            let index = queue
                .iter()
                .position(|path| *path == clean)
                .unwrap_or_else(|| {
                    queue.push(clean);
                    queue.len() - 1
                });
            modules[next].links.insert(item, index);
        }
        modules[next].items = items;
        next += 1;
    }
    match emit::translate(&ast, &symbols, &modules) {
        Ok(text) => std::fs::write(output, text).unwrap(),
        Err(error) => {
            eprintln!("{}: error: {}", locate(&modules, error.pos), error.message);
            exit(1);
        }
    }
}
