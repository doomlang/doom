import { byteLength, pushByte } from "std/bytes";
import { repeatByte } from "std/buffer";
import { appendJsonString } from "std/json";
import { appendI32 } from "std/num";
import { readWord } from "../frontend/arena.dm";
import { validPackagePlan } from "../frontend/package_plan.dm";

function appendPlanString(plan: &ByteBuffer, field: i32, output: &mut ByteBuffer): bool {
    const start = readWord(&plan, field);
    return appendJsonString(&plan, start, start + readWord(&plan, field + 4), &mut output);
}

function appendImports(plan: &ByteBuffer, table: i32, count: i32, output: &mut ByteBuffer): bool {
    let i = 0;
    while (i < count) {
        const alias = table + i * 12;
        if ((i > 0 && !repeatByte(44, 1, &mut output))
            || !appendPlanString(&plan, alias, &mut output)
            || !repeatByte(58, 1, &mut output)
            || !appendI32(readWord(&plan, alias + 8), &mut output)) { return false; }
        i = i + 1;
    }
    return repeatByte(125, 1, &mut output);
}

function appendFiles(plan: &ByteBuffer, table: i32, count: i32, output: &mut ByteBuffer): bool {
    let i = 0;
    while (i < count) {
        if ((i > 0 && !repeatByte(44, 1, &mut output))
            || !appendPlanString(&plan, table + i * 8, &mut output)) { return false; }
        i = i + 1;
    }
    return repeatByte(93, 1, &mut output);
}

function appendPackage(plan: &ByteBuffer, record: i32, output: &mut ByteBuffer): bool {
    let i = 0;
    const root = [123, 34, 114, 111, 111, 116, 34, 58]; // '{"root":'
    if (root.length > 1048576 - byteLength(output)) { return false; }
    while (i < root.length) { pushByte(output, root[i]); i = i + 1; }
    if (!appendPlanString(&plan, record, &mut output)) { return false; }
    const entry = [44, 34, 101, 110, 116, 114, 121, 34, 58]; // ',"entry":'
    if (entry.length > 1048576 - byteLength(output)) { return false; }
    i = 0;
    while (i < entry.length) { pushByte(output, entry[i]); i = i + 1; }
    if (!appendPlanString(&plan, record + 8, &mut output)) { return false; }
    const imports = [44, 34, 105, 109, 112, 111, 114, 116, 115, 34, 58, 123]; // ',"imports":{'
    if (imports.length > 1048576 - byteLength(output)) { return false; }
    i = 0;
    while (i < imports.length) { pushByte(output, imports[i]); i = i + 1; }
    if (!appendImports(&plan, readWord(&plan, record + 16), readWord(&plan, record + 20), &mut output)) { return false; }
    const files = [44, 34, 114, 101, 103, 105, 115, 116, 114, 121, 70, 105, 108, 101, 115, 34, 58, 91]; // ',"registryFiles":['
    if (files.length > 1048576 - byteLength(output)) { return false; }
    i = 0;
    while (i < files.length) { pushByte(output, files[i]); i = i + 1; }
    return appendFiles(&plan, readWord(&plan, record + 24), readWord(&plan, record + 28), &mut output)
        && repeatByte(125, 1, &mut output);
}

// The caller prints the buffer only if the entire graph fits and all paths are UTF-8.
export function renderPackageGraph(plan: &ByteBuffer, output: &mut ByteBuffer): bool {
    if (!validPackagePlan(&plan)) { return false; }
    let i = 0;
    const header = [123, 34, 112, 97, 99, 107, 97, 103, 101, 115, 34, 58, 91]; // '{"packages":['
    if (header.length > 1048576 - byteLength(output)) { return false; }
    while (i < header.length) { pushByte(output, header[i]); i = i + 1; }
    const count = readWord(&plan, 8);
    let id = 0;
    while (id < count) {
        if ((id > 0 && !repeatByte(44, 1, &mut output))
            || !appendPackage(&plan, 12 + id * 32, &mut output)) { return false; }
        id = id + 1;
    }
    return repeatByte(93, 1, &mut output) && repeatByte(125, 1, &mut output)
        && repeatByte(10, 1, &mut output);
}
