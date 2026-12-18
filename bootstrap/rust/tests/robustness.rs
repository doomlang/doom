use std::path::Path;

use doom_bootstrap::{bytecode, ir, semantic, source::Sources, verify};

const FIBONACCI: &str = include_str!("../../../examples/fibonacci.dm");
const CASES: u64 = 2048;

#[test]
fn mutated_source_produces_valid_diagnostics_or_verified_ir() {
    for case in 1..=CASES {
        let bytes = mutate(FIBONACCI.as_bytes(), case);
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("mutated.dm"),
                String::from_utf8_lossy(&bytes).into_owned(),
            )
            .unwrap();
        match semantic::check(source) {
            Ok(checked) => verify::verify(&ir::lower(&checked)).unwrap(),
            Err(errors) => {
                for diagnostic in errors {
                    assert!(
                        source.slice(diagnostic.span).is_some(),
                        "case {case}: {diagnostic:?}"
                    );
                    assert!(source.render(&diagnostic).starts_with("mutated.dm:"));
                }
            }
        }
    }
}

#[test]
fn mutated_bytecode_is_rejected_or_round_trips() {
    let mut sources = Sources::default();
    let source = sources.add(Path::new("seed.dm"), FIBONACCI.into()).unwrap();
    let seed = bytecode::encode(&ir::lower(&semantic::check(source).unwrap())).unwrap();
    let mut rejected = 0;
    let mut accepted = 0;
    for case in 1..=CASES {
        match bytecode::decode(&mutate(&seed, case)) {
            Ok(program) => {
                accepted += 1;
                let normalized = bytecode::encode(&program).unwrap();
                let decoded = bytecode::decode(&normalized).unwrap();
                assert_eq!(decoded.dump(), program.dump(), "case {case}");
            }
            Err(_) => rejected += 1,
        }
    }
    assert!(rejected > 0 && accepted > 0);
}

fn mutate(seed: &[u8], case: u64) -> Vec<u8> {
    let mut input = seed.to_vec();
    let mut state = case;
    let mut pick = || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        state as usize
    };
    for _ in 0..(1 + pick() % 6) {
        let offset = pick() % (input.len() + 1);
        match pick() % 4 {
            0 if offset < input.len() => input[offset] ^= 1 << (pick() % 8),
            1 if offset < input.len() => {
                input.remove(offset);
            }
            2 => input.insert(offset, pick() as u8),
            _ => input.truncate(offset),
        }
    }
    input
}
