// Changes to files.
import { createDirectory, createTemporaryDirectory, removeFile, removeTree, writeText } from "std/fs";
import { Thread } from "std/thread";
import { Duration, Instant, sleep } from "std/time";
import { Change, Watcher } from "std/watch";
import { assertText } from "std/testing";
import { System, system } from "std/os";

function shown(changes: &Vector<Change>, root: str): String {
    return changes.iterate().map((change) => `${change.kind} ${change.path[root.length + 1..].replace("\\", "/")}`).collect().join(", ");
}

test "changes below a directory" {
    const root = createTemporaryDirectory("watch")!;
    writeText(`${root}/a.txt`, "a")!;
    createDirectory(`${root}/target`)!;
    let watcher = Watcher.new(&root);
    watcher.ignored.push("target".toString());
    assert(watcher.changes().isEmpty() && watcher.changes().isEmpty());
    createDirectory(`${root}/src`)!;
    writeText(`${root}/src/b.txt`, "b")!;
    writeText(`${root}/a.txt`, "longer")!;
    writeText(`${root}/target/out`, "x")!;
    assertText(&shown(&watcher.changes(), &root), "Changed a.txt, Added src, Added src/b.txt");
    removeFile(`${root}/a.txt`)!;
    writeText(`${root}/src/b.txt`, "bb")!;
    assertText(&shown(&watcher.changes(), &root), "Removed a.txt, Changed src/b.txt");
    assert(watcher.changes().isEmpty());
    removeTree(&root)!;
    assertText(&shown(&watcher.changes(), &root), "Removed src, Removed src/b.txt");
}

test "waiting for a change of one file" {
    const root = createTemporaryDirectory("watch")!;
    const path = `${root}/settings.toml`;
    let watcher = Watcher.new(&path);
    watcher.pause = Duration.fromMilliseconds(5);
    assert(watcher.wait(Some(Duration.fromMilliseconds(20))).isEmpty());
    if (system() != System.Wasi) {
        const target = path.clone();
        let thread = Thread.start(move () => {
            sleep(Duration.fromMilliseconds(30));
            writeText(&target, "port = 80")!;
        })!;
        const start = Instant.now();
        const found = watcher.wait(null);
        assertText(&shown(&found, &root), "Added settings.toml");
        assert(start.elapsed() < Duration.fromSeconds(20));
        thread.join();
    }
    removeTree(&root)!;
}
