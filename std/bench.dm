// Measure how long functions take, for programs in the `bench` directory of a
// package, which `doom bench` runs.
//
//     function main(): void {
//         const text = "a,b,c".repeat(100);
//         bench("split", () => text.split(",").count());
//     }
import { sizeOf, volatileRead } from "./core/intrinsics.dm";
import { Duration, Instant } from "./time.dm";

export struct Measurement implements Display {
    // Time of one call. Half of the samples are faster than the median.
    median: Duration;
    fastest: Duration;
    calls: u64;

    function format(self: &Measurement, out: &mut String): void {
        out.push(`${self.median} median, ${self.fastest} fastest, ${self.calls} calls`);
    }
}

// Use a value in a way that the optimizer cannot remove.
export function keep<T>(value: &T): void {
    if (sizeOfValue(value) > 0) { const _ = unsafe { volatileRead(value as *const T as *const u8) }; }
}

function sizeOfValue<T>(_value: &T): usize {
    return sizeOf<T>();
}

// Call a function for about half a second, and return the times. The function
// returns something that depends on its work, or the optimizer could remove it.
export function measure<T>(run: () => T): Measurement {
    // Find a number of calls that takes long enough for the clock.
    const slice = Duration.fromMilliseconds(5);
    let batch: u64 = 1;
    while (sample(batch, run) < slice && batch < 1 << 40) { batch *= 2; }
    let samples = Vector<i64>.new();
    const start = Instant.now();
    while (samples.length < 5 || samples.length < 1000 && start.elapsed() < Duration.fromMilliseconds(500)) {
        samples.push(sample(batch, run).nanoseconds);
    }
    samples.sort();
    const each = (index: usize): Duration => Duration.fromNanoseconds(samples[index] / batch as i64);
    return Measurement { median: each(samples.length / 2), fastest: each(0), calls: batch * samples.length as u64 };
}

function sample<T>(count: u64, run: () => T): Duration {
    const start = Instant.now();
    for (const _ of 0..count) {
        const value = run();
        keep(&value);
    }
    return start.elapsed();
}

// Measure a function and print one line.
export function bench<T>(name: str, run: () => T): void {
    println(`${name.padEnd(24)} ${measure(run)}`);
}
