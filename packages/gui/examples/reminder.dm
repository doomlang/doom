// A reminder that lives next to the clock. Closing its window hides it, and
// Main+Shift+R brings it back from any program.
import { App, Assets, Menu, Role, Tray, WindowOptions } from "pkg/gui";
import { embedBytes } from "std/embed";
import { Duration, sleep } from "std/time";

const ICON = embedBytes("../tests/files/icon.png");

const PAGE = `<!doctype html>
<meta charset=utf-8>
<style>
    :root { color-scheme: light dark; font: 15px system-ui; }
    body { margin: 0; padding: 24px; display: grid; gap: 14px; }
    h1 { font-size: 18px; margin: 0; }
    form { display: grid; grid-template-columns: 1fr 80px auto; gap: 8px; }
    input, button { font: inherit; padding: 7px 10px; border-radius: 7px; border: 1px solid color-mix(in srgb, currentColor 25%, transparent); min-width: 0; }
    ul { margin: 0; padding: 0; list-style: none; opacity: .75; }
</style>
<h1>Remind me</h1>
<form>
    <input name=text placeholder='of the tea' required autofocus>
    <input name=seconds type=number min=1 value=5 title=Seconds>
    <button>Start</button>
</form>
<ul></ul>
<script>
    document.querySelector('form').onsubmit = async (event) => {
        event.preventDefault();
        const form = event.target, item = document.createElement('li');
        item.textContent = 'Waiting: ' + form.text.value;
        document.querySelector('ul').prepend(item);
        const [text, seconds] = [form.text.value, Number(form.seconds.value)];
        form.text.value = '';
        await doom.call('remind', [text, String(seconds)]);
        item.textContent = 'Done: ' + text;
    };
</script>`;

function main(): void {
    const app = App.new("Reminder", "org.doom-lang.reminder").expect("start");
    if (!app.isFirst()) { return; }
    app.setAssets(Assets.html(PAGE));
    app.setStaysOpen(true);
    const window = app.open(WindowOptions { width: 420, height: 220, remember: "main" }).expect("open");

    // Closing the window only hides it.
    const hidden = window.share();
    window.onClose(move () => {
        hidden.hide();
        return false;
    });

    const show = window.share();
    let menu = Menu.new();
    menu.item("Show", "", move () => show.focus());
    menu.line();
    const end = app.remote();
    menu.item("Quit Reminder", "", move () => end.stop());
    if (!app.setTray(Tray { icon: ICON, tooltip: "Reminder", menu: Some(menu) })) { println("this system has no icons next to the clock"); }
    let edit = Menu.edit();
    edit.line();
    edit.role(Role.Close);
    app.setMenus(Vector.of([edit]));

    const front = window.share();
    if (!app.addShortcut("Main+Shift+R", move () => front.focus())) { println("another program has the key"); }

    const remote = app.remote();
    app.handleInBackground("remind", move (values: Vector<String>) => {
        sleep(Duration.fromSeconds(values[1].parseI64() ?? 5));
        remote.notify("Reminder", &values[0]);
        return true;
    });
    app.run();
}
