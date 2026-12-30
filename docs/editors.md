# Editors and debuggers

How to use DOOM with an editor, and how to step through programs.

## Language server

`doom lsp` speaks the Language Server Protocol over standard input and output.
Point any client at it for `.dm` files. It provides errors and warnings while
typing, hover, go to definition, references, symbols, completion, and
formatting.

### Visual Studio Code

The extension in `editors/vscode` has the syntax colors and starts the
server. It is not in the marketplace yet. Package it with

```sh
cd editors/vscode
npm install
npx @vscode/vsce package
code --install-extension doom-language-*.vsix
```

Set `doom.path` when `doom` is not on your `PATH`.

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

Builds without `--release` contain debug information that refers to the DOOM
source. Breakpoints, stepping, and backtraces use `.dm` files and lines.
Variables and fields keep their names, and `tools/debugger.py` shows text and
vectors as their contents.

```sh
doom build main.dm -o app
gdb -x tools/debugger.py app
lldb -o "command script import tools/debugger.py" app
```

```text
(gdb) break main.dm:12 if count == 3
(gdb) run
(gdb) info locals
```

`--cflag -fsanitize=address,undefined` and `--cflag -fsanitize=thread` run a
program with the checks of the C compiler, which helps with `unsafe` code.
