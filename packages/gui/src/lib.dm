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
export { App, GuiError, Handlers, Permission, Remote, Tray } from "./app.dm";
export { Asset, Assets } from "./assets.dm";
export { Directory, Settings } from "./directory.dm";
export { Menu, Role } from "./menu.dm";
export { Feature } from "./offer.dm";
export { Update, Updater } from "./update.dm";
export { UpdateSettings } from "./manifest.dm";
export { Area, Screen } from "./place.dm";
export { Window, WindowEvent, WindowOptions } from "./window.dm";
