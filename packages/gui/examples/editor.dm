// A small text editor: files, dialogs, menus, and a question before changes are
// lost. The page in examples/editor becomes part of the program.
//
//     doom run examples/editor.dm
import { App, Assets, Menu, Window, WindowOptions } from "pkg/gui";
import { Cell, Rc } from "std/box";
import { embedDirectory } from "std/embed";
import { readText, writeText } from "std/fs";
import { Json, ToJson } from "std/json";
import { fileName } from "std/path";

const FILTERS = [("Text", "txt,md"), ("All files", "*")];

struct File implements ToJson { name: String; text: String; }

// What the program knows about the open file.
struct Editor {
    window: Window;
    path: Cell<String | null>;
    isChanged: Cell<bool>;

    function canLeave(self: &Editor): bool {
        return !self.isChanged.get() || self.window.confirm("Discard your changes?", "The file was changed since you saved it.", "Discard", "Cancel");
    }

    function open(self: &Editor): Result<File | null, String> {
        if (!self.canLeave()) { return Ok(null); }
        const path = self.window.chooseFile("", FILTERS) ?? return Ok(null);
        const text = readText(&path).mapErr((error) => `cannot open the file: ${error}`)?;
        const name = fileName(&path).toString();
        self.use(Some(path));
        return Ok(Some(File { name: name, text: text }));
    }

    // Returns the name of the file, or null when nobody chose one.
    function save(self: &Editor, text: str, asks: bool): Result<String | null, String> {
        const known = asks ? null : self.path.update((path) => path.clone());
        const path = known ?? self.window.chooseNewFile("Untitled.txt", "", FILTERS) ?? return Ok(null);
        writeText(&path, text).mapErr((error) => `cannot save the file: ${error}`)?;
        const name = fileName(&path).toString();
        self.use(Some(path));
        return Ok(Some(name));
    }

    function use(self: &Editor, path: String | null): void {
        const name = path.isSome() ? fileName(path!).toString() : "Untitled".toString();
        self.window.setTitle(`${name} - Editor`);
        const _ = self.path.replace(path);
        self.isChanged.set(false);
    }
}

function main(): void {
    const app = App.new("Editor").expect("start");
    app.setAssets(Assets.files(&embedDirectory("editor")));

    let file = Menu.new("File");
    const remote = app.remote();
    for (const (title, key, action) of [
        ("New", "Main+N", "new"), ("Open...", "Main+O", "open"), ("Save", "Main+S", "save"), ("Save As...", "Main+Shift+S", "saveAs"),
    ]) {
        // The page has the text, so it does the work and calls the program.
        const (sender, name) = (remote.share(), *action);
        file.item(title, key, move () => sender.emit("menu", &name));
    }
    app.setMenus(Vector.of([file]));

    const window = app.open(WindowOptions { width: 760, height: 560, minWidth: 360, minHeight: 240 }).expect("open");
    const editor = Rc.new(Editor { window: window.share(), path: Cell.new(null), isChanged: Cell.new(false) });
    const answers = app.with(editor.share());
    answers.handle("new", (editor, _: Json): Result<void, str> => {
        if (!editor.canLeave()) { return Err("Your changes are still here"); }
        editor.use(null);
        return Ok();
    });
    answers.handle("open", (editor, _: Json) => editor.open());
    answers.handle("save", (editor, text: String) => editor.save(&text, false));
    answers.handle("saveAs", (editor, text: String) => editor.save(&text, true));
    answers.handle("changed", (editor, isChanged: bool) => editor.isChanged.set(isChanged));
    window.onClose(move () => editor.get().canLeave());
    app.run();
}
