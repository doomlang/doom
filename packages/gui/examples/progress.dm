// A window with a title bar of its own, and work that takes a while. The work has
// its own thread, so the window stays responsive, and tells the page how far it is.
import { App, Assets, WindowOptions } from "pkg/gui";
import { Duration, sleep } from "std/time";

const PAGE = `<!doctype html>
<meta name='color-scheme' content='light dark'>
<style>
    * { box-sizing: border-box; }
    body { margin: 0; height: 100vh; display: grid; grid-template-rows: auto 1fr; font: 14px system-ui, sans-serif; user-select: none; }
    header { display: flex; align-items: center; padding: 6px 6px 6px 14px; background: #7c5cff; color: white; }
    header span { flex: 1; font-weight: 600; }
    header button { width: 34px; height: 26px; border: 0; border-radius: 5px; background: none; color: inherit; font-size: 15px; }
    header button:hover { background: #ffffff30; }
    main { display: grid; align-content: center; justify-items: center; gap: 16px; }
    progress { width: 260px; height: 10px; accent-color: #7c5cff; }
    main button { padding: 7px 18px; border: 0; border-radius: 6px; background: #7c5cff; color: white; font: inherit; }
    main button:disabled { opacity: .5; }
</style>
<header data-drag>
    <span>Progress</span>
    <button aria-label='Minimize' onclick='doom.window.minimize()'>&#8722;</button>
    <button aria-label='Close' onclick='doom.window.close()'>&#215;</button>
</header>
<main>
    <progress max='100' value='0'></progress>
    <output>Nothing to do</output>
    <button id='start'>Start</button>
</main>
<script>
    const bar = document.querySelector('progress');
    const output = document.querySelector('output');
    const start = document.querySelector('#start');
    doom.on('progress', (percent) => { bar.value = percent; output.textContent = percent + ' %'; });
    start.onclick = async () => {
        start.disabled = true;
        output.textContent = await doom.call('work', 50);
        start.disabled = false;
    };
</script>`;

function main(): void {
    const app = App.new("Progress").expect("start");
    app.setAssets(Assets.html(PAGE));
    const page = app.remote();
    app.handleInBackground("work", move (steps: i32) => {
        for (const step of 1..=steps) {
            sleep(Duration.fromMilliseconds(40));
            page.emit("progress", &(step * 100 / steps));
        }
        return `Finished ${steps} steps`;
    });
    const _ = app.open(WindowOptions { width: 380, height: 220, isFrameless: true, isResizable: false }).expect("open");
    app.run();
}
