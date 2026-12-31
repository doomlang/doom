// Files that become text of the program, for std/embed.
import { Compiler } from "./compiler.dm";
import { Value, nothing } from "./lower.dm";
import { Operand, OperandKind } from "./mir.dm";
import { ANY, ERROR, STR } from "./types.dm";
import { bitCast } from "std/core/intrinsics";
import { FileKind, metadata, readBytes, readDirectory } from "std/fs";
import { directory, isAbsolute, join } from "std/path";

const MAX_DEPTH: usize = 64;

extend Compiler {
    // Lower a call of `embedText`, `embedBytes`, or `embedDirectory`.
    function embed(self: &mut Compiler, node: u32, name: str, declaration: u32, operand: Operand): Value {
        if (operand.kind != OperandKind.Text) {
            self.errorAt(node, `the path for '${name}' must be a literal, because the file is read by the compiler`);
            return nothing(ERROR);
        }
        const wanted = self.text(operand.value as u32).toString();
        if (isAbsolute(&wanted) || wanted.isEmpty()) {
            self.errorAt(node, `the path for '${name}' starts at the directory of this file, so it cannot be '${wanted}'`);
            return nothing(ERROR);
        }
        const path = join(directory(&self.modules[self.frame.module].path), &wanted);
        let packed = Vector<u8>.new();
        const read = name == "embedDirectory" ? self.packDirectory(&path, "", 0, &mut packed) : self.readEmbedded(&path, &mut packed);
        if (read is Err(message)) {
            self.errorAt(node, message);
            return nothing(ERROR);
        }
        const isText = String.fromUtf8(&packed).isSome();
        if (name == "embedText" && !isText) {
            self.errorAt(node, `'${wanted}' is not valid text, use 'embedBytes'`);
            return nothing(ERROR);
        }
        const symbol = self.symbols.add(unsafe { bitCast<[]u8, str>(&packed) });
        const text = self.constant(OperandKind.Text, STR, symbol as u64);
        if (name == "embedText") { return text; }
        // Functions of the same module make the result out of the text.
        const helper = self.symbols.add(name == "embedBytes" ? "embeddedBytes" : "embeddedFiles");
        const found = *self.modules[self.owner(declaration)].scope.get(helper).expect("a function of std/embed");
        return self.invoke(node, self.freeFunction(found.id), Some(text), [], [], ANY);
    }

    private function readEmbedded(self: &mut Compiler, path: str, out: &mut Vector<u8>): Result<void, String> {
        const bytes = readBytes(path).mapErr((error) => `cannot read '${path}': ${error}`)?;
        self.embedded.push(path.toString());
        out.append(&bytes);
        return Ok();
    }

    private function packDirectory(self: &mut Compiler, root: str, below: str, depth: usize, out: &mut Vector<u8>): Result<void, String> {
        const path = below.isEmpty() ? root.toString() : `${root}/${below}`;
        if (depth == MAX_DEPTH) { return Err(`the directories below '${root}' are nested too deeply`); }
        let names = readDirectory(&path).mapErr((error) => `cannot read '${path}': ${error}`)?;
        names.sort();
        // A new file changes its directory.
        self.embedded.push(path);
        for (const name of &names) {
            if (name.startsWith(".")) { continue; }
            const child = below.isEmpty() ? name.clone() : `${below}/${name}`;
            const full = `${root}/${child}`;
            const info = metadata(&full).mapErr((error) => `cannot read '${full}': ${error}`)?;
            if (info.kind == FileKind.Directory) {
                self.packDirectory(root, &child, depth + 1, out)?;
                continue;
            }
            let content = Vector<u8>.new();
            self.readEmbedded(&full, &mut content)?;
            out.append(`${child.length} ${content.length} ${child}`.bytes());
            out.append(&content);
        }
        return Ok();
    }
}
