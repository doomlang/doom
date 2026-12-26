//! Per-invocation acceleration policy. Calibration is opt-in until a
//! measured crossover supports enabling it in ordinary builds.
use std::{
    cell::RefCell,
    time::{Duration, Instant},
};

use crate::{
    gpu::Classifier,
    lexer::{Token, lex, lex_classified},
    source::{Diagnostic, Source},
};

type Lexed = Result<Vec<Token>, Diagnostic>;

enum State<T> {
    Pending(usize),
    Cpu,
    Gpu { minimum: usize, device: T },
}

pub(crate) struct Adaptive<T = Classifier>(RefCell<State<T>>);

impl Adaptive {
    pub(crate) fn new() -> Result<Option<Self>, String> {
        let Some(value) = std::env::var_os("DOOM_GPU_MIN_BYTES") else {
            return Ok(None);
        };
        let minimum = value
            .to_str()
            .and_then(|value| value.parse::<usize>().ok())
            .filter(|&value| value > 0)
            .ok_or("DOOM_GPU_MIN_BYTES must be a positive byte count")?;
        Ok(Some(Self(RefCell::new(State::Pending(minimum)))))
    }

    #[cfg(test)]
    pub(crate) fn calibrated(device: Classifier) -> Self {
        Self(RefCell::new(State::Gpu { minimum: 1, device }))
    }

    pub(crate) fn lex(&self, source: &Source) -> Lexed {
        self.run(source, Classifier::new, Classifier::classify)
    }
}

impl<T> Adaptive<T> {
    fn run(
        &self,
        source: &Source,
        initialize: impl FnOnce() -> Result<T, String>,
        classify: impl FnOnce(&T, &[u8]) -> Result<Vec<u8>, String>,
    ) -> Lexed {
        let input = source.text().as_bytes();
        let mut state = self.0.borrow_mut();
        match &*state {
            State::Cpu => lex(source),
            State::Pending(minimum) if input.len() < *minimum => lex(source),
            State::Gpu { minimum, .. } if input.len() < *minimum => lex(source),
            State::Pending(_) => {
                // Use the CPU result of the calibration input as the reference.
                *state = State::Cpu;
                let start = Instant::now();
                let cpu = lex(source);
                let cpu_time = start.elapsed();
                if let Ok(device) = initialize() {
                    let start = Instant::now();
                    if let Ok(flags) = classify(&device, input) {
                        let gpu = lex_classified(source, &flags);
                        if cpu == gpu && favors_gpu(cpu_time, start.elapsed()) {
                            *state = State::Gpu {
                                minimum: input.len(),
                                device,
                            };
                        }
                    }
                }
                cpu
            }
            State::Gpu { device, .. } => match classify(device, input) {
                Ok(flags) => lex_classified(source, &flags).or_else(|_| lex(source)),
                Err(_) => {
                    // Retry the same immutable snapshot and avoid the failed
                    // backend for subsequent modules in this invocation.
                    *state = State::Cpu;
                    lex(source)
                }
            },
        }
    }
}

fn favors_gpu(cpu: Duration, gpu: Duration) -> bool {
    // Require at least 20% headroom for scheduling and timing noise.
    gpu.as_nanos() * 5 < cpu.as_nanos() * 4
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Sources;
    use std::path::Path;

    #[test]
    fn auto_skips_small_inputs_and_disables_gpu_after_loss() {
        let mut sources = Sources::default();
        let source = sources
            .add(
                Path::new("test.dm"),
                "function main(): i32 { return 42; }".into(),
            )
            .unwrap();
        let expected = lex(source).unwrap();
        let waiting = Adaptive::<()>(RefCell::new(State::Pending(512)));
        assert_eq!(
            waiting
                .run(
                    source,
                    || panic!("initialized below threshold"),
                    |_, _| unreachable!()
                )
                .unwrap(),
            expected
        );

        let pending = Adaptive::<()>(RefCell::new(State::Pending(1)));
        assert_eq!(
            pending
                .run(source, || Err("no adapter".into()), |_, _| unreachable!())
                .unwrap(),
            expected
        );
        assert!(matches!(*pending.0.borrow(), State::Cpu));

        let active = Adaptive(RefCell::new(State::Gpu {
            minimum: 1,
            device: (),
        }));
        assert_eq!(
            active
                .run(source, || unreachable!(), |_, _| Err("device lost".into()))
                .unwrap(),
            expected
        );
        assert_eq!(
            active
                .run(
                    source,
                    || unreachable!(),
                    |_, _| panic!("reused failed device")
                )
                .unwrap(),
            expected
        );

        assert!(!favors_gpu(
            Duration::from_millis(10),
            Duration::from_millis(9)
        ));
        assert!(favors_gpu(
            Duration::from_millis(10),
            Duration::from_millis(7)
        ));
    }
}
