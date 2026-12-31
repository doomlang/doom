// Desktop applications whose windows are web pages. The pages are written in HTML,
// CSS, and JavaScript, the rest of the program in DOOM, and the web view of the
// system shows them, so that nothing has to be shipped with the program.
//
//     import { App, Assets } from "pkg/gui";
//
//     function main(): void {
//         const app = App.new("Hello").expect("start");
//         app.setAssets(Assets.html("<h1></h1><script>
//             doom.call('greet', 'you').then((text) => { document.querySelector('h1').textContent = text; });
//         </script>"));
//         app.handle("greet", (name: String) => Ok<String, String>(`Hello, ${name}!`));
//         const _ = app.open();
//         app.run();
//     }
export { App, GuiError, Remote } from "./app.dm";
export { Assets } from "./assets.dm";
export { Menu } from "./menu.dm";
export { Window, WindowEvent, WindowOptions } from "./window.dm";
