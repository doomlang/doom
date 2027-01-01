# Editors and debuggers

DOOM has a language server, so your editor can show errors while you type, jump to
definitions, find references, and format files. It renames things in all files of a
project, fixes common mistakes for you, and shows the types that you left out. It is part
of `doom` and starts with `doom lsp`. Any editor that supports the Language Server
Protocol can use it.

Completion knows what belongs at the cursor. After `draw(` it starts with the variants of
the enum that `draw` takes, in a `match` with the cases, and in `Point { }` with the fields
that are still missing. When you pick a name of another module, such as `readText`, the
import is added for you.

## Setting up your editor

### Visual Studio Code

The extension is not in the marketplace yet. With a copy of the
[repository](https://github.com/doomlang/doom) and Node.js, you can install it
yourself:

```sh
cd editors/vscode
npm install
npx @vscode/vsce package
code --install-extension doom-language-*.vsix
```

If `doom` is not on your `PATH`, enter where it is in the setting `doom.path`.

### Neovim

```lua
vim.filetype.add({ extension = { dm = "doom" } })
vim.lsp.config("doom", { cmd = { "doom", "lsp" }, filetypes = { "doom" }, root_markers = { "doom.toml", ".git" } })
vim.lsp.enable("doom")
```

### Helix

```toml
# languages.toml
[language-server.doom]
command = "doom"
args = ["lsp"]

[[language]]
name = "doom"
scope = "source.doom"
file-types = ["dm"]
roots = ["doom.toml"]
language-servers = ["doom"]
```

## Debuggers

gdb and lldb work with programs that you build without `--release`. You can set
breakpoints in `.dm` files, step through them, and look at variables by name.
Load `tools/debugger.py` as well. It shows text, vectors, maps, sets, enums, and
optional values the way you would write them:

```sh
doom build main.dm -o app
gdb -x tools/debugger.py app
lldb -o "command script import tools/debugger.py" app
```

```text
(gdb) break main.dm:12 if count == 3
(gdb) run
(gdb) info locals
ages = Map of 2 = {["ann"] = 31, ["bob"] = 44}
shape = Circle = {radius = 1.5}
name = null
```

On Linux and on Macs with an Apple processor, functions have their names from the
source: `break main`, or `break Counter.hit` for a method. Inside a closure, you also see
what it captured. To stop where a program panics, use `break doom_rt_panic`.

If you write `unsafe` code or call C, the sanitizers of the C compiler can find
mistakes. Turn them on with `--cflag -fsanitize=address,undefined` or
`--cflag -fsanitize=thread`.
