// Functions that pages can call without a handler of the program.
import { Json } from "std/json";
import { Arc, Mutex } from "std/sync";
import { App } from "./app.dm";
import { openLink } from "./state.dm";
import { Update } from "./update.dm";

// What a page can do on its own with `doom.notify`, `doom.dialog`, and so on.
export enum Feature {
    // `doom.notify`
    Notifications,
    // `doom.dialog`. The page learns the paths that the user chooses, and nothing
    // else about files.
    Dialogs,
    // `doom.clipboard`
    Clipboard,
    // `doom.openLink`, for web and mail addresses.
    Links,
    // `doom.settings`. All windows share them with the program.
    Settings,
    // `doom.updates`, for programs from `App.fromPackage` that have `[gui.updates]`.
    Updates,
}

extend App {
    // Let pages use these features directly. Each one is something that a script
    // from elsewhere could use as well, so only name those that your pages need.
    function offer(self: &App, features: []Feature): void {
        for (const feature of features) {
            match (feature) {
                Notifications => {
                    const own = self.share();
                    self.handle("gui.notify", move (texts: Vector<String>) => own.notify(at(&texts, 0), at(&texts, 1)));
                },
                Clipboard => {
                    const (reader, writer) = (self.share(), self.share());
                    self.handle("gui.readClipboard", move (_: Json) => reader.clipboard());
                    self.handle("gui.writeClipboard", move (text: String) => writer.setClipboard(&text));
                },
                Links => self.handle("gui.openLink", (address: String) => openLink(&address)),
                Settings => {
                    const settings = self.settings().ok() ?? continue;
                    const other = settings.share();
                    self.handle("gui.getSetting", move (name: String): Json => settings.get<Json>(&name) ?? Json.Null);
                    self.handle("gui.setSetting", move (pair: Vector<Json>): Result<void, String> => {
                        const name = pair.get(0).andThen((name) => name.asText()) ?? return Err("a setting needs a name".toString());
                        return other.set(name, pair.get(1) ?? &Json.Null).mapErr((error) => `${error}`);
                    });
                },
                Dialogs => self.offerDialogs(),
                Updates => self.offerUpdates(),
            }
        }
    }

    private function offerUpdates(self: &App): void {
        const updater = Arc.new(self.updater());
        const found = Arc.new(Mutex.new<Update | null>(null));
        const (other, known, remote) = (updater.share(), found.share(), self.remote());
        self.handleInBackground("gui.checkForUpdate", move (_: Json): Result<Update | null, String> => {
            const update = updater.get().check()?;
            *found.get().lock().getMut() = update.clone();
            return Ok(update);
        });
        self.handleInBackground("gui.installUpdate", move (_: Json): Result<void, String> => {
            const update = known.get().lock().get().clone() ?? return Err("there is no update to install".toString());
            other.get().install(&update, (percent) => remote.emit("gui.update", &percent))?;
            remote.restart();
            return Ok();
        });
    }

    private function offerDialogs(self: &App): void {
        self.handleRaw("gui.chooseFile", move (window, value) => {
            const asked = Asked.from(value);
            return window.chooseFile(&asked.title, &asked.pairs()).toJson();
        });
        self.handleRaw("gui.chooseFiles", move (window, value) => {
            const asked = Asked.from(value);
            return window.chooseFiles(&asked.title, &asked.pairs()).toJson();
        });
        self.handleRaw("gui.chooseDirectory", move (window, value) => window.chooseDirectory(&Asked.from(value).title).toJson());
        self.handleRaw("gui.chooseNewFile", move (window, value) => {
            const asked = Asked.from(value);
            return window.chooseNewFile(&asked.name, &asked.title, &asked.pairs()).toJson();
        });
        self.handleRaw("gui.message", move (window, value) => {
            const texts = value.decode<Vector<String>>().ok() ?? Vector.new();
            window.showMessage(at(&texts, 0), at(&texts, 1));
            return Json.Null;
        });
        self.handleRaw("gui.confirm", move (window, value) => {
            const texts = value.decode<Vector<String>>().ok() ?? Vector.new();
            return window.confirm(at(&texts, 0), at(&texts, 1)).toJson();
        });
    }
}

function at(texts: &Vector<String>, index: usize): str { return texts.get(index).map((text) => text.asStr()) ?? ""; }

// The options of a dialog.
struct Asked {
    title: String;
    name: String;
    filters: Vector<Vector<String>>;

    function from(value: &Json): Asked {
        return Asked {
            title: value.field<String>("title").ok() ?? String.new(), name: value.field<String>("name").ok() ?? String.new(),
            filters: value.field<Vector<Vector<String>>>("filters").ok() ?? Vector.new(),
        };
    }

    function pairs(self: &Asked): Vector<(str, str)> {
        return self.filters.iterate().filter((pair) => pair.length == 2).map((pair) => (pair[0].asStr(), pair[1].asStr())).collect();
    }
}
