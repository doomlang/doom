# gui

Desktop applications for macOS, Windows, and Linux. The windows are web pages
in HTML, CSS, and JavaScript, and the rest of the program is DOOM.

![A text editor that was made with this package](https://raw.githubusercontent.com/doomlang/doom/main/packages/gui/images/editor.png)

The pages run in the web view that comes with the system: WebKit on macOS,
WebKitGTK on Linux, and WebView2 (Edge) on Windows. You ship one small file
instead of a browser.

You need [DOOM](https://doom-lang.org) and its command `gui`:

```sh
doom install gui
gui new notes --template react
cd notes
gui dev
```

That gives you a program with React, TypeScript, and Vite. The templates `vue`,
`svelte`, `solid`, `preact`, and `vite` work the same way and need
[Node.js](https://nodejs.org). Without `--template`, the pages are plain HTML, CSS,
and JavaScript, and nothing else is needed. While `gui dev` runs, a change to a
page shows up at once, and a change to the program starts it again.

`gui build` makes what you give to others: a disk image for macOS, a setup for
Windows, and packages for Linux.

The package also works without the command. This is a whole program:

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

There are more programs in [examples](https://github.com/doomlang/doom/tree/main/packages/gui/examples):
a text editor with files, menus, and dialogs (`editor.dm`), a window with its own
title bar that shows the progress of work (`progress.dm`), and a program that lives
next to the clock (`reminder.dm`).

- [Pages](#pages)
- [Calling the program](#calling-the-program)
- [Telling the page something](#telling-the-page-something)
- [Windows](#windows)
- [Menus and dialogs](#menus-and-dialogs)
- [Next to the clock](#next-to-the-clock)
- [Notifications and shortcuts](#notifications-and-shortcuts)
- [Printing and pictures](#printing-and-pictures)
- [Files, settings, and secrets](#files-settings-and-secrets)
- [Features for pages](#features-for-pages)
- [Working with Vite and other tools](#working-with-vite-and-other-tools)
- [What pages may do](#what-pages-may-do)
- [Giving the program to others](#giving-the-program-to-others)
- [Updates](#updates)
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

`Assets.made` asks a function for each file, for pictures or data that the program
makes itself, and `Assets.several` looks in one place after the other. Both answer
requests for a part of a file, so a `<video>` can jump to any place.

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

If you write TypeScript and did not start with `gui new`, copy
[`doom.d.ts`](https://github.com/doomlang/doom/blob/main/packages/gui/doom.d.ts)
into your sources for the types.

## Windows

```text
const window = app.open(WindowOptions { title: "Settings", path: "/settings.html", width: 480, height: 360 }).expect("open");
```

`WindowOptions` also has the smallest size, `isResizable`, `isOnTop`,
`isHidden`, and `hasInspector`, which adds the tools for developers to the menu
of the right mouse button. With `remember: "main"`, the window opens the next time
where the user left it. A `Window` can be moved, resized, hidden, zoomed,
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

A title bar over the page (`hasOverlayTitle`), a window that shows what is behind
it (`isTransparent`), and the blurred material of the system (`hasMaterial`) are
options as well. Linux has no such material, and shows it as a plain background.

There is more for single cases: `setProgress` for the bar on the icon in the
taskbar, `requestAttention`, `setProtected` against screenshots,
`setIgnoresMouse`, `setOpacity`, and `parent` for a window that belongs to another
one.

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
for windows. Other systems show them in every window. Call `setMenus` again to
change them. `check` adds an entry with a check mark, `submenu` another menu, and
`role` one that the system knows, such as `Role.Copy`. `window.showMenu(menu)` opens
a menu at the mouse, for example after a click with the right button.

A window has `chooseFile`, `chooseFiles`, `chooseDirectory`, `chooseNewFile`,
`showMessage`, `showWarning`, and `confirm`. They are the dialogs of the system,
and return when the user is done. `app.clipboard()` and `app.setClipboard(text)`
read and write text.

## Next to the clock

```text
let menu = Menu.new();
menu.item("Open", "", move () => window.focus());
menu.item("Quit", "", move () => own.stop());
app.setTray(Tray { icon: embedBytes("../icon.png"), tooltip: "Notes", menu: Some(menu) });
```

The icon is in the menu bar on macOS. A program that only lives there calls
`app.setStaysOpen(true)`, and hides its window instead of closing it:
`window.onClose(move () => { own.hide(); return false; })`. Set `background = true`
under `[gui.macos]` to keep it out of the dock.

GNOME shows such icons only with an extension, which Ubuntu has from the start.
`setTray` returns false when there is no place for the icon.

## Notifications and shortcuts

```text
app.notify("Export finished", "All 12 pages are in your documents.", Some(move () => window.focus()));
app.addShortcut("Main+Shift+Space", move () => window.focus());
```

A shortcut works whichever program has the focus. `addShortcut` returns false when
another program already uses it. Wayland does not allow such shortcuts.

macOS asks the user once whether notifications are welcome. Until `gui build` has put
the program into a bundle, they appear in the name of the script editor, and a click
does not come back to the program.

## Printing and pictures

`window.print()`, or `window.print()` of the page itself, opens the dialog of the
system. `window.savePdf(path, done)` writes the page to a file without a question,
and `window.savePicture(path, done)` writes what the window shows as a PNG. Style
the pages for paper with `@media print`.

## Files, settings, and secrets

- `app.directory(Directory.Data)` is the place for files of the program. There are
  others for settings, for what can be made again, and for logs.
- `app.settings()` keeps values in a JSON file: `settings.set("color", &color)` and
  `settings.get<String>("color")`.
- `app.setSecret("token", token)` keeps a password in the keychain of macOS, the
  credentials of Windows, or the secret service of Linux.
- `app.onOpen` hears of files and addresses that somebody opens with the program,
  and `WindowEvent.Dropped` of files that somebody drops on a window.
- `app.isFirst()` is false when the program already runs. End it then, and the
  first one hears in `onOpen` what the second one was asked to open.
- `app.openPath`, `revealPath`, and `trashPath` pass a file to the system.
- `app.setStartsAtLogin(true)` starts the program when the user logs in.
- `app.setKeepsAwake(true)` keeps the screen on.
- `app.isDark()` and `app.onThemeChange` follow the colors of the system. Pages have
  `prefers-color-scheme` for that.

## Features for pages

Pages can use some of this directly, without a handler for each function. The
program says which:

```text
app.offer([Feature.Notifications, Feature.Dialogs, Feature.Clipboard, Feature.Settings]);
```

```js
await doom.notify('Export finished', 'All 12 pages are in your documents.');
const path = await doom.dialog.chooseFile({ filters: { Pictures: ['png', 'jpg'] } });
await doom.clipboard.write(path);
await doom.settings.set('last', path);
const color = await doom.settings.get('color', 'blue');
```

Only name what your pages need. A script from elsewhere that gets into a page could
use it too.

## Working with Vite and other tools

`gui new` prepares all of this. For a program that you already have, tell the
command about your tool in `doom.toml`:

```toml
[gui.web]
directory = "web"
develop = "npm run dev -- --port 5173 --strictPort"
server = "http://localhost:5173"
build = "npm run build"
output = "web/dist"
```

The tool serves the pages while `gui dev` runs, so hot reloading works. Otherwise the
finished pages are part of the program:

```text
const app = App.fromPackage(embedText("../doom.toml")).expect("start");
if (!app.useDevelopment()) { app.setAssets(Assets.files(&embedDirectory("../web/dist"))); }
```

`useDevelopment` only accepts a server on your own computer, and only while the
variable `DOOM_GUI_PAGES` names it, which `gui dev` does.

Any tool that writes HTML, CSS, and JavaScript into a directory works, for example
Angular, Astro, or Next.js with `output: 'export'`. There is no Node.js in the
finished program, so what needs a server at runtime belongs into DOOM.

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

`gui build` makes these files in `target/bundle`. Each system makes its own, so
[build on all three](#building-on-github) for all three.

| System | Files |
| --- | --- |
| macOS | `.dmg` to install from, and `.app.tar.gz` for updates |
| Windows | `-setup.exe`, and `-portable.zip` for those who want no setup |
| Linux | `.deb`, `.rpm` if `rpmbuild` is there, and `.tar.gz` |

A small program with React takes about 500 KB.

`doom.toml` describes the program:

```toml
[gui]
name = "Notes"
identifier = "com.example.notes"
icon = "icon.png"
publisher = "Example <mail@example.com>"
copyright = "© 2027 Example"
category = "Office"
resources = ["dictionaries"]
schemes = ["notes"]

[[gui.files]]
name = "Note"
extensions = ["note"]
```

- The `identifier` names the directories of the program and tells the systems which
  one it is. Never change it after the first version.
- The `icon` is a square PNG with a side of 1024 dots. All other sizes and formats
  are made from it.
- `resources` are files that come along without being part of the program.
  `app.resources()` is the directory with them.
- `schemes` are kinds of addresses that open the program, such as `notes://today`,
  and `[[gui.files]]` are kinds of files. Both arrive in `app.onOpen`.
- The `category` is Utility, Development, Graphics, Photo, Music, Video, Game,
  Education, Finance, Office, Network, News, Science, or Health.

**Windows.** The setup asks nothing. It installs the program for the current user,
adds it to the start menu, and starts it. If WebView2 is missing, which can happen on
Windows 10, it gets that from Microsoft. `/S` installs without windows. Users remove the program in
the settings of Windows. Without a signature, Windows warns about new programs. If
you have a certificate, name the command that signs a file:

```toml
[gui.windows]
sign = "signtool sign /a /fd sha256 /tr http://timestamp.digicert.com /td sha256 %1"
```

Leave `console = false` under `[build]`, or a console opens next to the window.

**macOS.** Without a signature of a registered developer, other computers refuse to
open the program at first. With an Apple developer account, set your certificate and
the profile that `xcrun notarytool store-credentials` made:

```toml
[gui.macos]
identity = "Developer ID Application: Example (TEAM123456)"
profile = "notary"
```

`gui build` then signs the program, sends it to Apple, and waits for the answer. The
variables `DOOM_GUI_IDENTITY`, `APPLE_ID`, `APPLE_PASSWORD`, and `APPLE_TEAM_ID` do
the same on other machines. Further settings are `minimum` for the oldest version of
macOS, `universal = true` for Macs with processors of Intel and Apple at once,
`entitlements`, and `plist` for more values of Info.plist, which the camera and the
microphone need:

```toml
plist = { NSCameraUsageDescription = "Scans documents" }
```

**Linux.** The packages ask for WebKitGTK, which most desktops already have. They need
at least the version of glibc on the machine that built them, so build on an old
system, such as Ubuntu 22.04. More packages go into `deb = ["ffmpeg"]` and `rpm = ["ffmpeg"]`
under `[gui.linux]`.

### Building on GitHub

```yaml
on:
  push:
    tags: ["v*"]

env:
  # Where `doom install` puts the command
  DOOM_BIN: ${{ github.workspace }}/bin

jobs:
  build:
    strategy:
      matrix:
        os: [macos-latest, windows-latest, ubuntu-22.04]
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v7
      - uses: doomlang/setup-doom@v1
      - run: doom install gui
      - run: bin/gui build
        env:
          DOOM_GUI_KEY: ${{ secrets.DOOM_GUI_KEY }}
      - uses: actions/upload-artifact@v7
        with:
          name: ${{ matrix.os }}
          path: |
            target/bundle/*.*
            !target/bundle/*.app/**

  release:
    needs: build
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@v7
      - uses: doomlang/setup-doom@v1
      - run: doom install gui
      - uses: actions/download-artifact@v7
        with:
          path: files
          merge-multiple: true
      # Only for programs with updates
      - run: bin/gui updates files/update-*.json --output files/latest.json
      - run: |
          shopt -s nullglob
          gh release create "$GITHUB_REF_NAME" files/*.{dmg,exe,zip,deb,rpm,gz,json} --generate-notes
        env:
          GH_TOKEN: ${{ github.token }}
```

## Updates

A program can replace itself with its next version. The new one comes from any web
server, such as the releases on GitHub, and carries your signature, so that nobody
else can send one.

1. `gui key` makes a pair of keys. Put the public one into `doom.toml`, together
   with the address where programs look:

   ```toml
   [gui.updates]
   address = "https://github.com/you/notes/releases/latest/download/latest.json"
   key = "…"
   ```

2. Set the secret one as `DOOM_GUI_KEY` for `gui build`. Keep a copy in a safe place.
   Without it, you cannot update programs that are already out there.
3. `gui updates update-*.json` joins what each system wrote into `latest.json`. Upload
   it together with the other files.

In the program, `app.offer([Feature.Updates])` lets a page do the rest:

```js
const update = await doom.updates.check();
if (update && confirm(`Install version ${update.version}?`)) {
    await doom.updates.install((percent) => { bar.value = percent; });
}
```

The program starts again when the update is in place. In DOOM, `app.updater()` has
the same functions `check` and `install`. Programs from a package of Linux ask for
the password of an administrator, all others do not, unless an administrator
installed them on macOS. An update that is older, damaged, or signed by somebody else
is refused.

## Good to know

- The three web views are different browsers. Test on each system, and do not
  count on the newest features: the web view of macOS is as old as the system.
- There is one `App` in a program. Create it and call `run` on the main thread.
- Files of the program have the origin `app://localhost`, and
  `https://app.localhost` on Windows. `localStorage` works, but belongs to the
  web view. Keep what matters in files of your own.
- macOS 11, Windows 10, and Ubuntu 22.04 are the oldest systems this is meant
  for. The tests open real windows on macOS 15, Windows Server 2022 and 2025,
  and Ubuntu 22.04 and 24.04.

[Report a problem](https://github.com/doomlang/doom/issues), or ask in the
[discussions](https://github.com/doomlang/doom/discussions).
