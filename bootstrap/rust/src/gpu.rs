//! Optional GPU classification. The CPU lexer owns grammar and diagnostics.
use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    sync::{Arc, Mutex, mpsc},
    time::{Duration, Instant},
};

pub(crate) struct Classifier {
    device: wgpu::Device,
    queue: wgpu::Queue,
    pipeline: wgpu::ComputePipeline,
    failure: Arc<Mutex<Option<String>>>,
}

impl Classifier {
    pub(crate) fn new() -> Result<Self, String> {
        let instance = wgpu::Instance::default();
        let adapter =
            pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions::default()))
                .ok_or("no compatible GPU adapter for compiler classification")?;
        if adapter.get_info().device_type == wgpu::DeviceType::Cpu {
            return Err("compiler GPU mode requires a hardware adapter".into());
        }
        let (device, queue) = pollster::block_on(adapter.request_device(
            &wgpu::DeviceDescriptor {
                required_limits: wgpu::Limits::downlevel_defaults(),
                ..Default::default()
            },
            None,
        ))
        .map_err(|error| error.to_string())?;
        let failure = Arc::new(Mutex::new(None));
        let lost = Arc::clone(&failure);
        device.set_device_lost_callback(move |reason, message| {
            record_failure(&lost, format!("GPU device lost ({reason:?}): {message}"));
        });
        let uncaptured = Arc::clone(&failure);
        device.on_uncaptured_error(Box::new(move |error: wgpu::Error| {
            record_failure(&uncaptured, error.to_string());
        }));
        device.push_error_scope(wgpu::ErrorFilter::Validation);
        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("DOOM trivia classifier"),
            source: wgpu::ShaderSource::Wgsl(include_str!("trivia.wgsl").into()),
        });
        let pipeline = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some("DOOM trivia classifier"),
            layout: None,
            module: &shader,
            entry_point: Some("classify"),
            compilation_options: Default::default(),
            cache: None,
        });
        if let Some(error) = pollster::block_on(device.pop_error_scope()) {
            return Err(error.to_string());
        }
        Ok(Self {
            device,
            queue,
            pipeline,
            failure,
        })
    }

    pub(crate) fn classify(&self, bytes: &[u8]) -> Result<Vec<u8>, String> {
        self.check_health()?;
        // Some wgpu 24 backend failures unwind instead of reaching a callback.
        let result = catch_unwind(AssertUnwindSafe(|| {
            self.device.poll(wgpu::Maintain::Poll);
            self.check_health()?;
            self.dispatch(bytes)
        }))
        .unwrap_or_else(|_| Err("GPU backend failed during classification".into()));
        if let Err(error) = &result {
            record_failure(&self.failure, error.clone());
        }
        result
    }

    fn dispatch(&self, bytes: &[u8]) -> Result<Vec<u8>, String> {
        if bytes.is_empty() {
            return Ok(Vec::new());
        }
        let words = bytes.len().div_ceil(4);
        let size = (words * 4) as u64;
        let workgroups = u32::try_from(words.div_ceil(64)).map_err(|error| error.to_string())?;
        let limits = self.device.limits();
        if size + 4 > u64::from(limits.max_storage_buffer_binding_size)
            || workgroups > limits.max_compute_workgroups_per_dimension
        {
            return Err("source exceeds GPU classification limits".into());
        }
        let mut input = bytes.to_vec();
        input.resize(size as usize + 4, 0);
        let source = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("DOOM packed source"),
            size: size + 4,
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        self.check_health()?;
        self.queue.write_buffer(&source, 0, &input);
        self.check_health()?;
        let buffer = |label, usage| {
            self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size,
                usage,
                mapped_at_creation: false,
            })
        };
        let output = buffer(
            "DOOM trivia flags",
            wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC,
        );
        let readback = buffer(
            "DOOM trivia readback",
            wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
        );
        let bindings = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &self.pipeline.get_bind_group_layout(0),
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: source.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: output.as_entire_binding(),
                },
            ],
        });
        let mut encoder = self.device.create_command_encoder(&Default::default());
        {
            let mut pass = encoder.begin_compute_pass(&Default::default());
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &bindings, &[]);
            pass.dispatch_workgroups(workgroups, 1, 1);
        }
        encoder.copy_buffer_to_buffer(&output, 0, &readback, 0, size);
        self.queue.submit([encoder.finish()]);
        self.check_health()?;
        let slice = readback.slice(..);
        let (tx, rx) = mpsc::channel();
        slice.map_async(wgpu::MapMode::Read, move |result| {
            let _ = tx.send(result);
        });
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            self.check_health()?;
            self.device.poll(wgpu::Maintain::Poll);
            self.check_health()?;
            match rx.try_recv() {
                Ok(result) => {
                    result.map_err(|error| error.to_string())?;
                    break;
                }
                Err(mpsc::TryRecvError::Disconnected) => {
                    return Err("GPU readback callback disconnected".into());
                }
                Err(mpsc::TryRecvError::Empty) if Instant::now() >= deadline => {
                    return Err("GPU readback timed out".into());
                }
                Err(mpsc::TryRecvError::Empty) => std::thread::sleep(Duration::from_micros(100)),
            }
        }
        let flags = slice.get_mapped_range()[..bytes.len()].to_vec();
        readback.unmap();
        if flags.iter().any(|&tag| !matches!(tag, 0 | 1 | 3 | 4)) {
            return Err("invalid GPU classification flags".into());
        }
        Ok(flags)
    }
    fn check_health(&self) -> Result<(), String> {
        match self
            .failure
            .lock()
            .expect("GPU failure lock poisoned")
            .as_ref()
        {
            Some(error) => Err(error.clone()),
            None => Ok(()),
        }
    }
}

fn record_failure(failure: &Mutex<Option<String>>, message: String) {
    failure
        .lock()
        .expect("GPU failure lock poisoned")
        .get_or_insert(message);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{lexer, source::Sources};
    use std::{hint::black_box, path::Path, time::Instant};

    #[test]
    #[ignore = "requires a hardware GPU adapter"]
    fn destroyed_gpu_reports_device_failure() {
        let classifier = Classifier::new().unwrap();
        assert_eq!(classifier.classify(b"/* */").unwrap(), [0, 0, 1, 4, 0]);
        classifier.device.destroy();
        let error = classifier.classify(b"// lost").unwrap_err();
        assert!(
            error.contains("lost") || error.contains("destroy"),
            "{error}"
        );
        let automatic = crate::gpu_schedule::Adaptive::calibrated(classifier);
        let mut sources = Sources::default();
        for text in [
            "/* lost */ function main(): i32 { return 42; }",
            "/* unterminated",
        ] {
            let source = sources.add(Path::new("recover.dm"), text.into()).unwrap();
            assert_eq!(automatic.lex(source), lexer::lex(source));
        }
    }

    #[test]
    #[ignore = "requires a hardware GPU adapter"]
    fn gpu_trivia_matches_cpu() {
        let start = Instant::now();
        let classifier = Classifier::new().unwrap();
        println!(
            "adapter and pipeline: {:.3} ms",
            start.elapsed().as_secs_f64() * 1000.0
        );
        let device = lexer::Device::Gpu(classifier);
        let mut sources = Sources::default();
        for padding in 0..=17 {
            let filler = "x".repeat(padding);
            for text in [
                format!("{filler} /*雪*/ // ok\r\nlet name = \"/* literal */\";"),
                format!("/*{filler}"),
                format!("//{filler}雪"),
                format!("/*{filler}*/ @"),
            ] {
                let source = sources.add(Path::new("trivia.dm"), text).unwrap();
                match (lexer::lex(source), device.lex(source)) {
                    (Ok(cpu), Ok(gpu)) => assert_eq!(cpu, gpu),
                    (Err(cpu), Err(gpu)) => {
                        assert_eq!(cpu.span, gpu.span);
                        assert_eq!(cpu.message, gpu.message);
                    }
                    pair => panic!("GPU lexer disagreement: {pair:?}"),
                }
            }
        }
        let lexer::Device::Gpu(classifier) = &device else {
            unreachable!()
        };
        for size in [4096, 65536, 524288] {
            let text = "/* comment */\n".repeat(size / 14);
            let source = sources.add(Path::new("bench.dm"), text).unwrap();
            let cpu = lexer::lex(source).unwrap();
            assert_eq!(device.lex(source).unwrap(), cpu);
            let median = |mut run: Box<dyn FnMut()>| {
                let mut times = [0.0f64; 11];
                for time in &mut times {
                    let start = Instant::now();
                    run();
                    *time = start.elapsed().as_secs_f64() * 1000.0;
                }
                times.sort_by(f64::total_cmp);
                times[5]
            };
            let cpu = median(Box::new(|| {
                black_box(lexer::lex(source).unwrap());
            }));
            let classify = median(Box::new(|| {
                black_box(classifier.classify(source.text().as_bytes()).unwrap());
            }));
            let gpu = median(Box::new(|| {
                black_box(device.lex(source).unwrap());
            }));
            println!(
                "{} bytes: CPU lex {cpu:.3} ms; GPU classification with transfers {classify:.3} ms; GPU-assisted lex {gpu:.3} ms",
                source.text().len()
            );
        }

        let compiler = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../compiler/emit.dm");
        let start = Instant::now();
        let cpu = crate::project::check_path(&mut Sources::default(), &compiler).unwrap();
        let cpu_time = start.elapsed();
        let start = Instant::now();
        let gpu = crate::project::check_on(&mut Sources::default(), &compiler, device).unwrap();
        let gpu_time = start.elapsed();
        assert_eq!(
            crate::bytecode::encode(&crate::ir::lower(&cpu)).unwrap(),
            crate::bytecode::encode(&crate::ir::lower(&gpu)).unwrap()
        );
        println!(
            "compiler project check: CPU {:.3} ms; GPU {:.3} ms (single sample, initialized device)",
            cpu_time.as_secs_f64() * 1000.0,
            gpu_time.as_secs_f64() * 1000.0
        );
    }
}
