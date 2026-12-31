// What a program does with the system around its windows. Some of it changes the
// computer, so only machines for tests do everything.
import { App, Asset, Assets, Directory, Feature, Menu, Role, Tray, WindowOptions } from "pkg/gui";
import { Cell, Rc } from "std/box";
import { embedBytes } from "std/embed";
import { createTemporaryDirectory, exists, readBytes, removeTree, writeText } from "std/fs";
import { environment, exit } from "std/process";
import { Thread } from "std/thread";
import { Duration, sleep } from "std/time";
import { assertEqual } from "std/testing";

const PAGE = `<!doctype html><title>Test</title><body style='background: #204080'><h1>Hello</h1><script type=module>
    const part = await fetch('/data.bin', { headers: { Range: 'bytes=2-4' } });
    const whole = await fetch('/data.bin');
    await doom.settings.set('color', 'blue');
    const text = async (work) => { try { return String(await work()); } catch (error) { return 'error: ' + error.message; } };
    await doom.call('report', [
        String(whole.status), await whole.text(), await text(() => doom.settings.get('color')), await text(() => doom.settings.get('size', 7)),
        await text(() => doom.clipboard.read()),
        // Not every web view passes on which part a page wants.
        part.status + ' ' + await part.text(),
    ]);
</script>`;

const ICON = embedBytes("files/icon.png");

test "the system around the windows" {
    const isMachine = environment("CI").isSome();
    const _ = Thread.start(move () => {
        sleep(Duration.fromSeconds(40));
        println("the program did not finish");
        exit(1);
    });
    const app = App.new("Doom Test", "org.doom-lang.gui-test").expect("start");
    app.setAssets(Assets.several(Vector.of([
        Assets.made(move (path) => path == "data.bin" ? Some(Asset.new("text/plain", Vector.from("0123456789".bytes()))) : null),
        Assets.html(PAGE),
    ])));

    // Menus with everything that they can have
    let recent = Menu.new("Recent & Old");
    recent.item("One", "", move () => {});
    recent.line();
    recent.disabled("Nothing else");
    let file = Menu.new("File");
    file.item("Open", "Main+O", move () => {});
    file.submenu(recent);
    file.check("Autosave", "Control+Alt+Up", true, move () => {});
    file.role(Role.Close);
    app.setMenus(Vector.of([file, Menu.edit()]));

    let actions = Menu.new();
    actions.item("Show", "", move () => {});
    const hasTray = app.setTray(Tray { icon: ICON, tooltip: "Test", menu: Some(actions), onClick: Some(move () => {}) });
    println(`tray: ${hasTray}`);
    assert(!app.setTray(Tray { icon: "no picture".bytes() }));
    app.setIcon(ICON);

    const screens = app.screens();
    assert(screens.length > 0 && screens.some((screen) => screen.isMain && screen.area.width > 0 && screen.free.width <= screen.area.width));
    println(`dark: ${app.isDark()}, shortcut: ${app.addShortcut("Control+Alt+Shift+F19", move () => {})}`);
    app.removeShortcut("Control+Alt+Shift+F19");
    app.setKeepsAwake(true);
    app.setKeepsAwake(false);
    app.setBadge(3);
    app.setBadge(0);

    const settings = app.settings().expect("settings");
    settings.remove("size").expect("write");
    settings.remove("color").expect("write");
    assert(app.directory(Directory.Cache).expect("cache").contains("org.doom-lang.gui-test"));
    app.offer(&[Feature.Settings]);

    const window = app.open(WindowOptions {
        width: 400, height: 300, remember: "main", background: "#204080", hasInspector: true,
    }).expect("open");
    window.setOpacity(90);
    window.setOpacity(100);
    window.setResizable(false);
    window.setResizable(true);
    window.setProgress(40);
    window.setProgress(null);
    window.setSkipsTaskbar(true);
    window.setSkipsTaskbar(false);
    window.setProtected(true);
    window.setProtected(false);
    window.setIgnoresMouse(true);
    window.setIgnoresMouse(false);
    assert(!window.isMinimized() && window.scale() >= 1.0);
    const child = app.open(WindowOptions { width: 200, height: 100, parent: Some(&window), isTransparent: true, hasMaterial: true, path: "/child" }).expect("child");
    assert(child.isVisible());
    child.close();

    const directory = createTemporaryDirectory("gui").expect("directory");
    const reported = Rc.new(Cell.new(Vector<String>.new()));
    const (seen, own, end, place) = (reported.share(), window.share(), app.remote(), directory.clone());
    app.handle("report", move (values: Vector<String>) => {
        if (own.size().0 != 400 || seen.get().update((seen) => seen.length) > 0) { return; }
        const _ = seen.get().replace(values);
        const (other, last, left, second) = (own.share(), end.share(), seen.share(), place.clone());
        own.savePicture(&`${place}/page.png`, move (result) => {
            left.get().update((left) => left.push(`picture: ${result.isOk()}`));
            const (last, left) = (last.share(), left.share());
            other.savePdf(&`${second}/page.pdf`, move (result) => {
                left.get().update((left) => left.push(`pdf: ${result.isOk()}`));
                last.quit();
            });
        });
    });
    app.run();

    const values = reported.get().replace(Vector.new());
    println(values.join(", "));
    assertEqual(values[..5].join(", ").asStr(), "200, 0123456789, blue, 7, error: the program has no handler 'gui.readClipboard'");
    assert(values[5] == "206 234" || values[5] == "200 0123456789", values[5]);
    assertEqual(values[6..].join(", ").asStr(), "picture: true, pdf: true");
    assert(readBytes(&`${directory}/page.png`).expect("picture").startsWith(&[0x89, 'P', 'N', 'G']));
    assert(readBytes(&`${directory}/page.pdf`).expect("pdf").startsWith("%PDF".bytes()));
    assert(settings.get<String>("color") == null, "these settings were loaded before");
    assert(app.settings().expect("settings").get<String>("color") == Some("blue".toString()));
    app.removeTray();

    if (isMachine) {
        println(`secrets: ${app.setSecret("token", "äöü secret")}`);
        if (app.secret("token") is Some(secret)) { assertEqual(secret.asStr(), "äöü secret"); }
        assert(app.removeSecret("token") == false || app.secret("token") == null);
        println(`notification: ${app.notify("Doom", "A test")}`);
        assert(!app.startsAtLogin());
        app.setStartsAtLogin(true).expect("start at login");
        assert(app.startsAtLogin());
        app.setStartsAtLogin(false).expect("no start at login");
        assert(!app.startsAtLogin());
        const old = `${directory}/old.txt`;
        writeText(&old, "old").expect("write");
        println(`trash: ${app.trashPath(&old)}, ${!exists(&old)}`);
    }
    removeTree(&directory).expect("clean up");
}
