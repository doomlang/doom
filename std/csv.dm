// Comma-separated values from RFC 4180.

// Yields one record at a time. Quoted fields can contain separators, line
// breaks, and doubled quotes.
export struct CsvReader implements Iterator<Vector<String>> {
    private text: str;
    private separator: u8;
    private at: usize;

    function new(text: str): CsvReader {
        return CsvReader.withSeparator(text, ',');
    }

    @caller
    function withSeparator(text: str, separator: u8): CsvReader {
        assert(separator < 128, "the separator must be ASCII");
        return CsvReader { text: text, separator: separator, at: 0 };
    }

    function next(self: &mut CsvReader): Vector<String> | null {
        const text = self.text;
        if (self.at >= text.length) { return null; }
        let record = Vector<String>.new();
        while (true) {
            let field = String.new();
            if (self.at < text.length && text[self.at] == '"') {
                self.at += 1;
                while (self.at < text.length) {
                    const end = text.indexOfFrom("\"", self.at) ?? text.length;
                    field.push(text[self.at..end]);
                    self.at = end + 1;
                    if (self.at >= text.length || text[self.at] != '"') { break; }
                    field.push("\"");
                    self.at += 1;
                }
            }
            const start = self.at.min(text.length);
            self.at = start;
            while (self.at < text.length && text[self.at] != self.separator && text[self.at] != '\n') { self.at += 1; }
            let end = self.at;
            const last = end == text.length || text[end] == '\n';
            if (last && end > start && text[end - 1] == '\r') { end -= 1; }
            field.push(text[start..end]);
            record.push(field);
            self.at += 1;
            if (last) { return record; }
        }
        return null;
    }
}

// Append one record with a CRLF ending. Fields are quoted when needed.
export function writeRecord(fields: []String, out: &mut String): void {
    for (const i of 0..fields.length) {
        if (i != 0) { out.push(","); }
        const field = fields[i].asStr();
        const plain = !field.contains(",") && !field.contains("\"") && !field.contains("\n") && !field.contains("\r");
        if (plain) { out.push(field); } else { out.push(`"${field.replace("\"", "\"\"")}"`); }
    }
    out.push("\r\n");
}
