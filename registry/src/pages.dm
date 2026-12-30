// The pages for people. They work without scripts.
import { isYanked, newestVersion, Store, textAt } from "./store.dm";
import { Json } from "std/json";
import { DateTime } from "std/time";

const STYLE = `
:root { color-scheme: light dark; --line: #8884; --soft: #8881; --accent: #c2410c; }
* { box-sizing: border-box; }
body { font: 16px/1.6 system-ui, sans-serif; max-width: 48rem; margin: 0 auto; padding: 2rem 1rem 4rem; }
a { color: var(--accent); text-decoration: none; } a:hover { text-decoration: underline; }
header { display: flex; gap: 1rem; align-items: center; margin-bottom: 2rem; }
header a { font-weight: 700; font-size: 1.2rem; color: inherit; }
form { flex: 1; } input { width: 100%; padding: .5rem .75rem; font: inherit; border: 1px solid var(--line); border-radius: .5rem; background: transparent; color: inherit; }
ul { list-style: none; padding: 0; } li { padding: .75rem 0; border-top: 1px solid var(--line); }
li p, .soft { margin: 0; opacity: .7; } h1 { margin: 0; }
code, pre { font: 14px/1.5 ui-monospace, monospace; background: var(--soft); border-radius: .5rem; }
code { padding: .1rem .4rem; } pre { padding: 1rem; overflow-x: auto; white-space: pre-wrap; }
table { width: 100%; border-collapse: collapse; } td { padding: .4rem 0; border-top: 1px solid var(--line); }
`;

// Text that others wrote never becomes markup.
function escape(text: str): String {
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&#39;");
}

function page(title: str, query: str, content: str): String {
    return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escape(title)}</title>
<style>${STYLE}</style>
</head>
<body>
<header><a href="/">DOOM packages</a><form action="/"><input type="search" name="q" value="${escape(query)}" placeholder="Search packages" aria-label="Search packages"></form></header>
<main>
${content}
</main>
</body>
</html>
`;
}

export function home(store: &Store, query: str): String {
    const found = store.search(query, 50);
    let out = String.from(query.isEmpty() ? "<h2>Recently published</h2>\n" : `<h2>Results for “${escape(query)}”</h2>\n`);
    if (found.isEmpty()) { out.push(query.isEmpty() ? "<p>There are no packages yet.</p>\n" : "<p>No package fits.</p>\n"); }
    out.push("<ul>\n");
    for (const item of &found) {
        const name = escape(textAt(item, "name"));
        out.push(`<li><a href="/packages/${name}">${name}</a> <span class="soft">${escape(textAt(item, "version"))}</span><p>${escape(textAt(item, "description"))}</p></li>\n`);
    }
    out.push("</ul>\n");
    return page("DOOM packages", query, &out);
}

export function details(index: &Json): String {
    const name = textAt(index, "name");
    const newest = newestVersion(index);
    const version = newest == null ? "" : textAt(newest!, "version");
    let out = `<h1>${escape(name)}</h1>\n<p>${escape(textAt(index, "description"))}</p>\n<pre>doom add ${escape(name)}</pre>\n<table>\n`;
    const row = (label: str, value: str): String => value.isEmpty() ? String.new() : `<tr><td>${label}</td><td>${value}</td></tr>\n`;
    out.push(&row("Version", &escape(version)));
    out.push(&row("License", &escape(textAt(index, "license"))));
    const repository = textAt(index, "repository");
    // Other schemes could run scripts.
    const isLink = repository.startsWith("https://");
    const link = escape(repository);
    out.push(&row("Repository", &(isLink ? `<a href="${link}" rel="nofollow noopener">${link}</a>` : link)));
    const owners = (index.get("owners") ?? &Json.Null).asArray().map((owner) => escape(owner.asText() ?? ""));
    out.push(&row("Owners", owners.join(", ").asStr()));
    let needs = Vector<String>.new();
    if (newest != null) {
        for (const item of (newest!.get("dependencies") ?? &Json.Null).asArray()) {
            const other = escape(textAt(item, "name"));
            needs.push(`<a href="/packages/${other}">${other}</a> ${escape(textAt(item, "version"))}`);
        }
    }
    out.push(&row("Dependencies", needs.join("<br>").asStr()));
    out.push("</table>\n");
    const readme = textAt(index, "readme");
    if (!readme.isEmpty()) { out.push(`<h2>Read me</h2>\n<pre>${escape(readme)}</pre>\n`); }
    out.push("<h2>Versions</h2>\n<table>\n");
    let versions = Vector<Json>.from((index.get("versions") ?? &Json.Null).asArray());
    versions.asMutSlice().reverse();
    for (const item of &versions) {
        const day = DateTime.fromUnix(((item.get("published") ?? &Json.Null).asInt() ?? 0) * 1000000000);
        const date = `${day}`;
        out.push(&row(`${escape(textAt(item, "version"))}${isYanked(item) ? " (taken back)" : ""}`, date[..date.length.min(10)]));
    }
    out.push("</table>\n");
    return page(`${name} · DOOM packages`, "", &out);
}

export function missing(): String {
    return page("Not found", "", "<h1>Not found</h1>\n<p>There is no such page.</p>\n");
}
