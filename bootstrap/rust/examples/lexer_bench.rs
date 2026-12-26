use std::{hint::black_box, path::Path, time::Instant};

use doom_bootstrap::{bytecode, ir, lexer, project, source::Sources};

fn report(label: &str, iterations: usize, mut run: impl FnMut()) {
    run();
    let mut samples = [0.0; 11];
    for sample in &mut samples {
        let start = Instant::now();
        for _ in 0..iterations {
            run();
        }
        *sample = start.elapsed().as_secs_f64() * 1_000_000.0 / iterations as f64;
    }
    samples.sort_by(f64::total_cmp);
    println!("{label}: {:.2} us median", samples[samples.len() / 2]);
}

fn main() {
    println!("scalar-lexer = {}", cfg!(feature = "scalar-lexer"));
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let mut sources = Sources::default();
    let snippet = format!(
        "//{}\n/*{}*/ let value = 42;\n",
        "x".repeat(240),
        "x".repeat(240)
    );
    let comments = sources
        .add(Path::new("comments.dm"), snippet.repeat(1024))
        .unwrap();
    report(
        "comment-heavy lex (1024 line and 1024 block comments)",
        30,
        || {
            black_box(lexer::lex(black_box(comments)).unwrap());
        },
    );

    let parser = sources
        .load(&root.join("compiler/frontend/parser.dm"))
        .unwrap();
    report("compiler parser source lex", 500, || {
        black_box(lexer::lex(black_box(parser)).unwrap());
    });

    let entry = root.join("compiler/emit.dm");
    report("compiler project load, check, lower and encode", 20, || {
        let checked = project::check_path(&mut Sources::default(), &entry).unwrap();
        black_box(bytecode::encode(&ir::lower(&checked)).unwrap());
    });
}
