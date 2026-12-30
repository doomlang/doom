// How long the steps of a build take, for `--timings`.
import { printError } from "std/io";
import { Duration, Instant } from "std/time";

export struct Timings {
    private enabled: bool;
    private start: Instant;
    private last: Duration;

    function new(enabled: bool): Timings {
        return Timings { enabled: enabled, start: Instant.now(), last: Duration.fromNanoseconds(0) };
    }

    // Report the time since the previous mark.
    function mark(self: &mut Timings, name: str): void {
        if (!self.enabled) { return; }
        const now = self.start.elapsed();
        const milliseconds = now.minus(self.last).seconds() * 1000.0;
        self.last = now;
        printError(`${milliseconds.toFixed(1).padStart(8)} ms  ${name}`);
    }

    function total(self: &Timings): void {
        if (!self.enabled) { return; }
        printError(`${(self.start.elapsed().seconds() * 1000.0).toFixed(1).padStart(8)} ms  total`);
    }
}
