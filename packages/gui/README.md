# gui

Desktop applications for macOS, Windows, and Linux. The windows are web pages
in HTML, CSS, and JavaScript, and the rest of the program is DOOM.

![A text editor that was made with this package](https://raw.githubusercontent.com/doomlang/doom/main/packages/gui/images/editor.png)

The pages run in the web view that comes with the system: WebKit on macOS,
WebKitGTK on Linux, and WebView2 (Edge) on Windows. You ship one small file
instead of a browser.

```sh
doom new hello
cd hello
doom add gui
```

```typescript
import { App, Assets } from "pkg/gui";

const PAGE = `<!doctype html>
<form><input placeholder='Your name'> <button>Greet</button></form>
<p></p>
<script>
    document.querySelector('form').onsubmit = async (event) => {
        event.preventDefault();
        const name = document.querySelector('input').value;
        document.querySelector('p').textContent = await doom.call('greet', name);
    };
</script>`;

function main(): void {
    const app = App.new("Hello").expect("start");
    app.setAssets(Assets.html(PAGE));
    app.handle("greet", move (name: String) => `Hello, ${name}!`);
    const _ = app.open().expect("open");
    app.run();
}
```

There are three programs in [examples](https://github.com/doomlang/doom/tree/main/packages/gui/examples):
`hello.dm`, a text editor with files, menus, and dialogs (`editor.dm`), and a
window with its own title bar that shows the progress of work (`progress.dm`).

- [Pages](#pages)
- [Calling the program](#calling-the-program)
- [Telling the page something](#telling-the-page-something)
- [Windows](#windows)
- [Menus and dialogs](#menus-and-dialogs)
- [Working with Vite and other tools](#working-with-vite-and-other-tools)
- [What pages may do](#what-pages-may-do)
- [Giving the program to others](#giving-the-program-to-others)
- [Good to know](#good-to-know)

## Pages

For more than one file, keep them in a directory and make it part of the
program:

```text
import { embedDirectory } from "std/embed";

app.setAssets(Assets.files(&embedDirectory("../web")));
```

`index.html` is the first page. Files refer to each other as on a web server,
with `<script src="app.js">` or `<img src="/images/logo.png">`. An address
without an ending that has no file, such as `/settings`, shows `index.html`, so
routers of React, Vue, or Svelte work.

`Assets.directory("web")` reads the files again for every request. Use it while
you work on the pages, and reload to see a change without building.

## Calling the program

`doom.call(name, value)` in the page calls the function that `app.handle` has for
that name. It returns a promise.

```text
struct Search implements FromJson { text: String; limit: i32; }
struct Hit implements ToJson { title: String; page: i32; }

app.handle("search", move (search: Search): Result<Vector<Hit>, String> => {
    if (search.text.isEmpty()) { return Err("Write something to search for".toString()); }
    return Ok(find(&search.text, search.limit));
});
```

```js
const hits = await doom.call('search', { text: 'dragon', limit: 10 });
```

The value can be any type that implements `FromJson`, and a value that does not
fit rejects the promise with a message. Results implement `ToJson`, or are a
`Result`, whose error rejects the promise. Take a `Json` if there is no value.

Several functions often work with the same state. `app.with` passes it to each
of them:

```text
const notes = app.with(Rc.new(Notes.load()));
notes.handle("add", (notes, text: String) => notes.add(text));
notes.handle("list", (notes, _: Json) => notes.all());
```

These functions run on the main thread, and the window waits for them. For
anything slow, use `app.handleInBackground`, which gives every call a thread.

## Telling the page something

`emit` sends an event with a value, and `doom.on` listens for it:

```text
window.emit("saved", &path);     // one window
app.emit("saved", &path);        // all windows
```

```js
const stop = doom.on('saved', (path) => { status.textContent = `Saved ${path}`; });
```

Windows belong to the main thread. On another one, use `app.remote()`. It has
`emit`, `run` for a function that has to run on the main thread, and `quit`.

If you write TypeScript, copy
[`doom.d.ts`](https://github.com/doomlang/doom/blob/main/packages/gui/doom.d.ts)
into your sources for the types.

## Windows

```text
const window = app.open(WindowOptions { title: "Settings", path: "/settings.html", width: 480, height: 360 }).expect("open");
```

`WindowOptions` also has the smallest size, `isResizable`, `isOnTop`,
`isHidden`, and `hasInspector`, which adds the tools for developers to the menu
of the right mouse button. A `Window` can be moved, resized, hidden, zoomed,
minimized, maximized, and made fullscreen. `share()` gives you another handle of
the same window.

`window.onEvent` hears when the page was loaded, when the size or focus changes,
and when the window was closed. `window.onClose` decides whether it may close:

```text
window.onClose(move () => editor.get().isSaved() || own.confirm("Discard your changes?", "They are not saved yet."));
```

With `isFrameless`, a window has no title bar. Give a part of the page the
attribute `data-drag` to move the window with it, and use `doom.window.close()`,
`minimize()`, and `toggleMaximize()` for your own buttons.

`app.run()` returns when the last window is closed. Call
`app.setStaysOpen(true)` if the program should go on without one.

## Menus and dialogs

```text
let file = Menu.new("File");
file.item("Open...", "Main+O", move () => open());
file.line();
file.item("Close", "", move () => close());
app.setMenus(Vector.of([file]));
```

`Main` is the command key on macOS and the control key elsewhere. macOS shows
menus at the top of the screen, and adds those for the program, for editing, and
for windows. Other systems show them in every window that you open afterwards.

A window has `chooseFile`, `chooseFiles`, `chooseDirectory`, `chooseNewFile`,
`showMessage`, `showWarning`, and `confirm`. They are the dialogs of the system,
and return when the user is done. `app.clipboard()` and `app.setClipboard(text)`
read and write text.

## Working with Vite and other tools

Let the tool serve the pages while you develop, so that changes show up at once.
A finished build goes into the program:

```text
if (environment("DEV").isSome()) {
    app.useServer("http://localhost:5173");
} else {
    app.setAssets(Assets.files(&embedDirectory("../web/dist")));
}
```

Leave `useServer` out of what you give to others: whatever answers at that
address can call your functions.

## What pages may do

Treat a page like a stranger who may call your functions, and check what it
sends. Some things are taken care of:

- Only the pages of your program, and those of `useServer`, get the object `doom`.
  Foreign pages in an `<iframe>` do not.
- A link that leads out of the program opens in the browser of the user. Only
  web and mail addresses do.
- Pages can only load files of the program, because of a
  [content security policy](https://developer.mozilla.org/docs/Web/HTTP/CSP).
  If yours need something from the internet, allow just that:

  ```text
  app.setContentPolicy("default-src 'self' 'unsafe-inline' data: blob:; connect-src 'self' https://api.example.com");
  ```

- Requests for files cannot leave the directory of `Assets.directory`.

Put text from users into pages with `textContent`, not `innerHTML`. Do not offer
a function that runs any command or reads any path that the page asks for.

## Giving the program to others

`doom build --release` makes one file with everything in it.

**Windows.** Add `console = false` under `[build]` in your `doom.toml`, or a
console opens next to the window. WebView2 is part of Windows 11, and of Windows
10 with its updates. On a system without it, `App.new` returns
`GuiError.NoWebView`, and the user needs the
[runtime](https://developer.microsoft.com/microsoft-edge/webview2/) of Microsoft.
For an icon, link a resource file with the number 1: `link = ["icon.res"]` under
`[build.windows]`.

**macOS.** Put the program into a bundle, which is a directory:

```text
Hello.app/Contents/Info.plist
Hello.app/Contents/MacOS/hello
Hello.app/Contents/Resources/hello.icns
```

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>Hello</string>
    <key>CFBundleIdentifier</key><string>com.example.hello</string>
    <key>CFBundleExecutable</key><string>hello</string>
    <key>CFBundleIconFile</key><string>hello</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
```

To open it on other computers without a warning, it has to be signed and
notarized with an Apple developer account.

**Linux.** Users need WebKitGTK, which most desktops already have. The package is
`libwebkit2gtk-4.1-0` on Debian and Ubuntu, `webkit2gtk4.1` on Fedora, and
`webkit2gtk-4.1` on Arch.

## Good to know

- The three web views are different browsers. Test on each system, and do not
  count on the newest features: the web view of macOS is as old as the system.
- There is one `App` in a program. Create it and call `run` on the main thread.
- Files of the program have the origin `app://localhost`, and
  `https://app.localhost` on Windows. `localStorage` works, but belongs to the
  web view. Keep what matters in files of your own.
- Icons next to the clock, notifications, and printing are missing so far.
- macOS 11, Windows 10, and Ubuntu 22.04 are the oldest systems this is meant
  for. The tests open real windows on macOS 15, Windows Server 2022 and 2025,
  and Ubuntu 22.04 and 24.04.

[Report a problem](https://github.com/doomlang/doom/issues), or ask in the
[discussions](https://github.com/doomlang/doom/discussions).
