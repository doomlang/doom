// Opens real windows, so these tests need a screen. On Linux without one, run
// them with xvfb-run.
import { App, Assets, WindowOptions } from "pkg/gui";
import { Rc, Cell } from "std/box";
import { FromJson, Json, ToJson } from "std/json";
import { Duration, sleep } from "std/time";
import { Arc, Mutex } from "std/sync";
import { Thread } from "std/thread";
import { exit } from "std/process";

struct Sum implements FromJson { left: i32; right: i32; }

struct Note implements ToJson { title: String; size: usize; }

// The page reports what it finds with `check(name, value)`, and `done` ends it.
const PAGE = `<!doctype html><title>Test</title><link rel=stylesheet href=/style.css><body><script src='/test.js'></script>`;

const SCRIPT = `
const check = (name, value) => doom.call('check', [name, value]);
const text = (work) => work.then((value) => JSON.stringify(value), (error) => 'error: ' + error.message);
addEventListener('load', async () => {
    try {
        await check('sum', await text(doom.call('sum', { left: 2, right: 40 })));
        await check('object', await text(doom.call('note', 'Grüße 👋 \\u2028 </script>')));
        await check('failure', await text(doom.call('fail')));
        await check('wrong value', await text(doom.call('sum', { left: 'x' })));
        await check('unknown', await text(doom.call('nothing')));
        await check('background', (await Promise.all([1, 2, 3].map((n) => doom.call('slow', n)))).join());
        await check('style', getComputedStyle(document.body).marginTop);
        await check('missing file', String((await fetch('/missing.txt')).status));
        await check('escape', String((await fetch('/..%2f..%2fsecret.txt')).status));
        await check('query', await (await fetch('/a%20b.txt?x=1')).text());
        await check('fallback', String((await fetch('/some/route')).status));
        await check('policy', await new Promise((resolve) => {
            document.addEventListener('securitypolicyviolation', () => resolve('blocked'), { once: true });
            fetch('https://example.com/').then(() => resolve('loaded'), () => {});
        }));
        await check('frozen', String(Object.isFrozen(doom)));
        const event = new Promise((resolve) => doom.once('greeting', resolve));
        await doom.call('emit');
        await check('event', await event);
        // A foreign frame has no way to call the program.
        const frame = document.createElement('iframe');
        frame.srcdoc = '<script>try { (window.webkit ? webkit.messageHandlers.doom : chrome.webview).postMessage(\\'[1,"forged",null]\\'); } catch {} </' + 'script>';
        await new Promise((resolve) => { frame.onload = resolve; document.body.append(frame); });
        doom.window.setTitle('Changed');
        await doom.call('done', innerWidth + 'x' + innerHeight);
    } catch (error) { doom.call('done', 'failed: ' + error); }
});`;

test "pages and the program talk to each other" {
    // A page that hangs must not stop the tests for good.
    const progress = Arc.new(Mutex.new(String.new()));
    const (watched, noted, failed) = (progress.share(), progress.share(), progress.share());
    const _ = Thread.start(move () => {
        sleep(Duration.fromSeconds(30));
        println(`the window did not finish, it got to:\n${*watched.get().lock().get()}`);
        exit(1);
    });
    const app = App.new("Test").expect("start");
    assert(App.new("Second").err().map((error) => `${error}`) == Some("the program already has an App".toString()));
    app.setAssets(Assets.files([
        ("index.html", PAGE.bytes()), ("test.js", SCRIPT.bytes()), ("/style.css", "body { margin: 7px }".bytes()), ("a b.txt", "found".bytes()),
    ]));
    const found = Rc.new(Cell.new(Vector<String>.new()));
    const log = found.share();
    app.handle("check", move (pair: Vector<String>) => {
        const text = pair.join("=");
        noted.get().lock().getMut().push(`${text}\n`);
        log.get().update((log) => log.push(text.clone()));
    });
    app.handle("sum", move (sum: Sum) => sum.left + sum.right);
    app.handle("note", move (title: String) => Note { size: title.length, title: title });
    app.handle("fail", move (_: Json): Result<i32, String> => Err("it \"failed\"".toString()));
    app.handleInBackground("slow", move (n: i32) => {
        sleep(Duration.fromMilliseconds(20));
        return n * 10;
    });
    const forged = Rc.new(Cell.new(false));
    const mark = forged.share();
    app.handle("forged", move (_: Json) => mark.get().replace(true));
    const remote = app.remote();
    app.handle("emit", move (_: Json) => {
        remote.emit("greeting", &"hello".toString());
        return true;
    });

    const window = app.open(WindowOptions { width: 500, height: 300, minWidth: 200, minHeight: 100 }).expect("open");
    const size = Rc.new(Cell.new(String.new()));
    const (last, own) = (size.share(), window.share());
    app.handle("done", move (value: String) => {
        const _ = last.get().replace(value);
        own.close();
        return true;
    });
    const events = Rc.new(Cell.new(Vector<String>.new()));
    const seen = events.share();
    window.onEvent(move (event) => {
        const name = match (event) { Loaded => "loaded", Closed => "closed", Failed(message) => {
            failed.get().lock().getMut().push(`failed: ${message}\n`);
            "failed"
        }, _ => "" };
        if (name != "") { seen.get().update((seen) => seen.push(name.toString())); }
    });
    app.run();

    const expected = [
        "sum=42", "object={\"title\":\"Grüße 👋 \u{2028} </script>\",\"size\":26}", "failure=error: it \"failed\"",
        "wrong value=error: left: expected a whole number, found \"x\"", "unknown=error: the program has no handler 'nothing'", "background=10,20,30",
        "style=7px", "missing file=404", "escape=404", "query=found", "fallback=200", "policy=blocked", "frozen=true", "event=hello",
    ];
    found.get().update((found) => {
        for (const i of 0..expected.length.max(found.length)) {
            const (left, right) = (found.get(i).map((text) => text.asStr()) ?? "nothing", expected.get(i).map((text) => *text) ?? "nothing");
            assert(left == right, `${left} instead of ${right}`);
        }
    });
    size.get().update((size) => assert(size == "500x300", *size));
    events.get().update((events) => assert(events.join(" ") == "loaded closed", events.join(" ")));
    assert(!forged.get().get() && !window.isOpen());
}
