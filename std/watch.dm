// Notice changes to files, for programs that build, reload, or synchronize.
import { FileKind, metadata, walkDirectory } from "./fs.dm";
import { replace } from "./memory.dm";
import { fileName } from "./path.dm";
import { SortedMap } from "./sortedmap.dm";
import { Duration, Instant, sleep } from "./time.dm";

export enum ChangeKind implements Copy, Equal, Display { Added, Changed, Removed }

export struct Change implements Clone, Equal, Display {
    kind: ChangeKind;
    // Starts with the path that was given to the watcher.
    path: String;
}

struct Stamp implements Copy, Equal {
    kind: FileKind;
    size: u64;
    modified: i64;
}

// Compares a file, or everything below a directory, with how it was before.
//
//     let watcher = Watcher.new("src");
//     while (true) {
//         for (const change of &watcher.wait(null)) { println(change); }
//     }
//
// This looks at the size and the time of every file, which works on all systems
// and for network drives. A thousand files take some milliseconds, so leave out
// directories with very many of them.
export struct Watcher {
    // Names of files and directories to leave out, such as "node_modules".
    // Set this before the first call of `wait` or `changes`.
    ignored: Vector<String>;
    // How long `wait` sleeps before it looks again.
    pause: Duration;
    private path: String;
    // The state before, or null when nobody looked yet.
    private known: SortedMap<String, Stamp> | null;

    function new(path: str): Watcher {
        return Watcher { ignored: Vector.new(), pause: Duration.fromMilliseconds(100), path: path.toString(), known: null };
    }

    // Everything that changed since the last call, sorted by path. The first
    // call remembers how things are and returns nothing. A directory is listed
    // when it appears or goes away, and so is everything inside of it.
    //
    // Async programs call this between two calls of `sleep` of `std/async`.
    function changes(self: &mut Watcher): Vector<Change> {
        let found = Vector<Change>.new();
        const next = self.look();
        const before = replace(&mut self.known, null);
        if (before is Some(before)) {
            for (const (path, stamp) of &next) {
                match (before.get(path)) {
                    None => found.push(Change { kind: ChangeKind.Added, path: path.clone() }),
                    Some(old) => {
                        // The time of a directory changes with its contents.
                        const isSame = *old == *stamp || old.kind == FileKind.Directory && stamp.kind == FileKind.Directory;
                        if (!isSame) { found.push(Change { kind: ChangeKind.Changed, path: path.clone() }); }
                    },
                }
            }
            for (const path of before.keys()) {
                if (!next.has(path)) { found.push(Change { kind: ChangeKind.Removed, path: path.clone() }); }
            }
            found.sortBy((left, right) => left.path.compare(&right.path));
        }
        self.known = Some(next);
        return found;
    }

    // Wait until something changes. The result is empty if nothing did within
    // the limit. Null waits forever.
    function wait(self: &mut Watcher, limit: Duration | null): Vector<Change> {
        const start = Instant.now();
        while (true) {
            const found = self.changes();
            if (!found.isEmpty()) { return found; }
            const rest = limit == null ? self.pause : limit! - start.elapsed();
            if (rest <= Duration.fromNanoseconds(0)) { return found; }
            sleep(rest < self.pause ? rest : self.pause);
        }
    }

    private function look(self: &Watcher): SortedMap<String, Stamp> {
        let found = SortedMap<String, Stamp>.new();
        // Files can go away at any moment, so errors mean that nothing is there.
        const info = metadata(&self.path).ok() ?? return found;
        if (info.kind != FileKind.Directory) {
            found.set(self.path.clone(), Stamp { kind: info.kind, size: info.size, modified: info.modified });
            return found;
        }
        let walk = walkDirectory(&self.path);
        while (walk.next() is Some(entry)) {
            const entry = entry.ok() ?? continue;
            if (self.ignored.contains(&fileName(&entry.path).toString())) {
                walk.skipContents();
                continue;
            }
            // For a link, this is the file behind it.
            const info = metadata(&entry.path).ok() ?? continue;
            found.set(entry.path, Stamp { kind: entry.kind, size: info.size, modified: info.modified });
        }
        return found;
    }
}
