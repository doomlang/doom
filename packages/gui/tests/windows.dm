// Several windows, and what the program does with them.
import { App, Assets, Menu, WindowOptions } from "pkg/gui";
import { Cell, Rc } from "std/box";
import { Json } from "std/json";
import { environment, exit } from "std/process";
import { Thread } from "std/thread";
import { Duration, sleep } from "std/time";
import { assertEqual } from "std/testing";

const PAGE = `<!doctype html><title>Test</title><script>
    doom.on('question', (text) => doom.call('answer', text + ' ' + location.pathname));
    doom.call('ready');
</script>`;

struct Found {
    answers: Cell<Vector<String>>;
    ready: Cell<i32>;
    refusals: Cell<i32>;
    closed: Cell<i32>;
}

test "several windows" {
    const _ = Thread.start(move () => {
        sleep(Duration.fromSeconds(30));
        println("the windows did not finish");
        exit(1);
    });
    const app = App.new("Test").expect("start");
    app.setAssets(Assets.html(PAGE));
    let menu = Menu.new("File");
    menu.item("Nothing & more", "Main+Shift+7", move () => {});
    menu.line();
    menu.item("Function key", "F5", move () => {});
    app.setMenus(Vector.of([menu]));

    const found = Rc.new(Found { answers: Cell.new(Vector.new()), ready: Cell.new(0), refusals: Cell.new(0), closed: Cell.new(0) });
    const first = app.open(WindowOptions { path: "first", width: 420, height: 260 }).expect("first");
    const second = app.open(WindowOptions { path: "/second", width: 320, height: 200, isFrameless: true, isHidden: true }).expect("second");
    assert(first.isOpen() && second.isOpen() && !first.isSame(&second) && first.isSame(&first.share()));
    assert(first.isVisible() && !second.isVisible());
    assertEqual(first.size(), (420, 260));

    // It refuses to close once.
    const (asked, other) = (found.share(), found.share());
    second.onClose(move () => asked.get().refusals.replace(asked.get().refusals.get() + 1) > 0);
    second.onEvent(move (event) => { if (event is Closed) { other.get().closed.set(1); } });

    const remote = app.remote();
    const handlers = app.with(found.share());
    handlers.handle("ready", move (found, _: Json) => {
        found.ready.set(found.ready.get() + 1);
        if (found.ready.get() < 2) { return; }
        const sender = remote.share();
        // Asks both pages from another thread.
        const _ = Thread.start(move () => sender.emit("question", &"who"));
    });
    const (left, right, end) = (first.share(), second.share(), app.remote());
    handlers.handle("answer", move (found, answer: String) => {
        const count = found.answers.update((answers) => {
            answers.push(answer.clone());
            return answers.length;
        });
        if (count < 2) { return; }
        right.show();
        assert(right.isVisible());
        right.setTitle("Second");
        right.setMinimumSize(100, 100);
        right.setSize(360, 240);
        right.setZoom(125);
        right.center();
        left.close();
        assert(!left.isOpen());
        // The first request is refused, and the second one ends the program.
        end.quit();
        end.quit();
    });
    app.run();

    const answers = found.get().answers.update((answers) => {
        answers.sort();
        return answers.join(", ");
    });
    assertEqual(answers.asStr(), "who /first, who /second");
    assertEqual(found.get().refusals.get(), 2);
    assertEqual(found.get().closed.get(), 1);
    assert(!second.isOpen());
    // Not on the computer of somebody who works with it.
    if (environment("CI").isSome()) {
        app.setClipboard("Grüße 👋");
        assert(app.clipboard() == Some("Grüße 👋".toString()));
    }
    // Links can only lead to the web and to mail.
    assert(!app.openLink("file:///etc/passwd") && !app.openLink("javascript:alert(1)"));
}
