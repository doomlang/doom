// The smallest useful program: a page that calls a function.
import { App, Assets, WindowOptions } from "pkg/gui";

const PAGE = `<!doctype html>
<style>
    body { font: 16px system-ui; display: grid; place-content: center; gap: 1em; height: 100vh; margin: 0; }
</style>
<form>
    <input placeholder='Your name' autofocus>
    <button>Greet</button>
</form>
<output></output>
<script>
    document.querySelector('form').onsubmit = async (event) => {
        event.preventDefault();
        const name = document.querySelector('input').value;
        document.querySelector('output').textContent = await doom.call('greet', name);
    };
</script>`;

function main(): void {
    const app = App.new("Hello").expect("start");
    app.setAssets(Assets.html(PAGE));
    app.handle("greet", move (name: String) => `Hello, ${name}!`);
    const _ = app.open(WindowOptions { width: 420, height: 240 }).expect("open");
    app.run();
}
