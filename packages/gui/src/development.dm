// What a program does differently while the command `gui dev` runs it.
import { exists } from "std/fs";
import { directory } from "std/path";
import { environment, executablePath } from "std/process";

// A server or a directory with the pages.
export const PAGES = "DOOM_GUI_PAGES";
// Where the resources are before they are part of a bundle.
export const RESOURCES = "DOOM_GUI_RESOURCES";

// The pages for development, or null in all other cases. They can call the program,
// so only this computer may have them.
export function developmentPages(): String | null {
    return environment(PAGES).filter((pages) => !pages.isEmpty() && (!pages.contains("://") || isLocal(pages)));
}

export function resourceDirectory(): String {
    if (environment(RESOURCES).filter((path) => !path.isEmpty()) is Some(path)) { return path; }
    const own = directory(&(executablePath().ok() ?? String.new())).toString();
    const bundled = `${own}/../Resources`;
    return own.endsWith(".app/Contents/MacOS") && exists(&bundled) ? bundled : own;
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
