// Diagnostics as JSON, for editors, scripts, and agents.
import { Severity, Sources } from "./source.dm";
import { Json } from "std/json";

function place(sources: &Sources, position: u32, prefix: str, out: &mut Json): void {
    const at = sources.locate(position);
    out.set(prefix.isEmpty() ? "line" : "endLine", Json.Int(at.line as i64));
    out.set(prefix.isEmpty() ? "column" : "endColumn", Json.Int(at.column as i64));
}

// Append every diagnostic. Notes belong to the message before them.
export function describe(sources: &Sources, out: &mut Json): void {
    let items = Vector<Json>.new();
    let notes = Vector<Json>.new();
    for (const item of &sources.diagnostics) {
        const at = sources.locate(item.start);
        const file = &sources.files[at.file];
        let entry = Json.object();
        const severity = match (item.severity) { Error => "error", Warning => "warning", Note => "note" };
        entry.set("severity", Json.from(severity));
        entry.set("message", Json.from(&item.message));
        entry.set("file", Json.from(&file.path));
        place(sources, item.start, "", &mut entry);
        place(sources, item.end.max(item.start), "end", &mut entry);
        entry.set("source", Json.from(file.text[at.lineStart..at.lineEnd].trim()));
        match (&item.fix) {
            Some(fix) => {
                let change = Json.object();
                place(sources, fix.start, "", &mut change);
                place(sources, fix.end, "end", &mut change);
                change.set("text", Json.from(&fix.text));
                entry.set("fix", change);
            },
            None => {},
        }
        if (item.severity == Severity.Note && !items.isEmpty()) {
            notes[notes.length - 1].push(entry);
            continue;
        }
        items.push(entry);
        notes.push(Json.array());
    }
    for (const i of 0..items.length) {
        if (notes[i].count() > 0) { items[i].set("notes", notes[i].clone()); }
        out.push(items[i].clone());
    }
}
