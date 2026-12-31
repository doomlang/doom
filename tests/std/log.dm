import { Level, Logger } from "std/log";
import { DateTime } from "std/time";

test "log lines" {
    const time = DateTime.parse("2026-01-02T03:04:05Z")!;
    let log = Logger.new(Level.Info).with("port", 8080).with("name", "a b").with("empty", "");
    assert(!log.enabled(Level.Debug) && log.enabled(Level.Warn) && !Logger.new(Level.Off).enabled(Level.Error));
    const line = log.line(Level.Info, "ready\nnow", &time);
    assert(line.contains("INFO") && line.contains("ready\\nnow") && line.contains(" port=8080 name=\"a b\" empty=\"\""));
    const forged = Logger.new(Level.Info).line(Level.Info, "a\r\x1b[2Jb\tc", &time);
    assert(forged.contains("a\\r\\x1b[2Jb\tc") && !forged.contains("\r"), &forged);
    log = Logger.new(Level.Debug);
    log.json = true;
    assert(log.with("path", "a\"b").line(Level.Error, "bad", &time) == `{"time":"${time}","level":"ERROR","message":"bad","path":"a\\"b"}\n`);
    assert(Logger.levelNamed("warn")! == Level.Warn && Logger.levelNamed("loud") == null);
}
