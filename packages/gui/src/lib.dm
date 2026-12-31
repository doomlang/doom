// Desktop applications whose windows are web pages. The pages are written in HTML,
// CSS, and JavaScript, and the rest of the program in DOOM. The web view of the
// system shows them, so a program does not bring a browser along.
//
//     import { App, Assets } from "pkg/gui";
//
//     const PAGE = `<h1></h1><script>
//         doom.call('greet', 'you').then((text) => { document.querySelector('h1').textContent = text; });
//     </script>`;
//
//     function main(): void {
//         const app = App.new("Hello").expect("start");
//         app.setAssets(Assets.html(PAGE));
//         app.handle("greet", move (name: String) => `Hello, ${name}!`);
//         const _ = app.open().expect("open");
//         app.run();
//     }
export { App, GuiError, Handlers, Remote } from "./app.dm";
export { Assets } from "./assets.dm";
export { Menu } from "./menu.dm";
export { Window, WindowEvent, WindowOptions } from "./window.dm";
