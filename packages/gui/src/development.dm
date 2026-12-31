// What a program does differently while the command `gui dev` runs it.
import { App } from "./app.dm";
import { Assets } from "./assets.dm";
import { exists } from "std/fs";
import { directory } from "std/path";
import { environment, executablePath } from "std/process";
import { Thread } from "std/thread";
import { Watcher } from "std/watch";

// A server or a directory with the pages.
export const PAGES = "DOOM_GUI_PAGES";
// Where the resources are before they are part of a bundle.
export const RESOURCES = "DOOM_GUI_RESOURCES";

extend App {
    // While `gui dev` runs the program, load the pages from the development server or
    // from their files, which reloads them after a change. False in all other cases,
    // where the program has to use the pages that are part of it.
    //
    //     if (!app.useDevelopment()) { app.setAssets(Assets.files(&embedDirectory("../web"))); }
    function useDevelopment(self: &App): bool {
        const pages = environment(PAGES).filter((pages) => !pages.isEmpty()) ?? return false;
        if (pages.contains("://")) {
            // Pages can call the program, so only this computer may have them.
            if (!isLocal(&pages)) { return false; }
            self.useServer(&pages);
            return true;
        }
        self.setAssets(Assets.directory(&pages));
        const remote = self.remote();
        const _ = Thread.start(move () => {
            let watcher = Watcher.new(&pages);
            const _ = watcher.changes();
            while (true) {
                const _ = watcher.wait(null);
                remote.reload();
            }
        });
        return true;
    }

    // The directory with the resources from doom.toml.
    function resources(self: &App): String {
        if (environment(RESOURCES).filter((path) => !path.isEmpty()) is Some(path)) { return path; }
        const own = directory(&(executablePath().ok() ?? String.new())).toString();
        const bundled = `${own}/../Resources`;
        return own.endsWith(".app/Contents/MacOS") && exists(&bundled) ? bundled : own;
    }
}

function isLocal(address: str): bool {
    const rest = address.splitOnce("://").map((parts) => parts.1) ?? return false;
    const host = rest[..rest.indexOf("/") ?? rest.length];
    if (host.contains("@")) { return false; }
    const name = host.startsWith("[") ? host[..(host.indexOf("]") ?? 0) + 1] : host[..host.indexOf(":") ?? host.length];
    return ["localhost", "127.0.0.1", "[::1]"].contains(&name);
}

test "only this computer has pages for development" {
    assert(isLocal("http://localhost:5173") && isLocal("http://127.0.0.1/a") && isLocal("http://[::1]:80"));
    assert(!isLocal("http://localhost.example.com") && !isLocal("http://user@example.com") && !isLocal("https://example.com:80") && !isLocal("http://localhost:1@example.com"));
}
