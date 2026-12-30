// C headers for the functions and layouts that a library exports.
import { EXPORTED, EXTERN_C, Kind } from "./ast.dm";
import { Compiler, InstanceKind } from "./compiler.dm";
import { TypeKind } from "./types.dm";

struct Header {
    compiler: &mut Compiler;
    types: String;
    // Types that were written, or that have no form in C.
    done: Map<u32, bool>;

    // Declare a variable or member of a type. The name can be empty.
    function declare(self: &mut Header, type: u32, name: str, node: u32): String {
        const ty = self.compiler.types.get(type);
        const space = name.length > 0 ? " " : "";
        const simple = match (ty.kind) {
            Void | Never => "void",
            Bool => "bool",
            I8 => "int8_t",
            I16 => "int16_t",
            I32 => "int32_t",
            I64 => "int64_t",
            Isize => "intptr_t",
            U8 => "uint8_t",
            U16 => "uint16_t",
            U32 => "uint32_t",
            U64 => "uint64_t",
            Usize => "uintptr_t",
            F32 => "float",
            F64 => "double",
            I128 => "__int128",
            U128 => "unsigned __int128",
            _ => "",
        };
        if (simple.length > 0) { return `${simple}${space}${name}`; }
        match (ty.kind) {
            Pointer => {
                const inner = self.compiler.types.argument(type, 0);
                const qualifier = ty.data == 1 ? "" : "const ";
                return `${qualifier}${self.declare(inner, `*${name}`, node)}`;
            },
            Array => {
                const inner = self.compiler.types.argument(type, 0);
                return self.declare(inner, `${name}[${ty.data}]`, node);
            },
            ForeignFunction => {
                const list = self.compiler.types.argumentList(type);
                let params = String.new();
                for (const i of 0..list.length - 1) {
                    if (i > 0) { params.push(", "); }
                    params.push(self.declare(list[i], "", node));
                }
                const text = `(*${name})(${params.isEmpty() ? "void" : params.asStr()})`;
                return self.declare(list[list.length - 1], &text, node);
            },
            Struct => {
                const declaration = self.compiler.ast.get(ty.data);
                const isPlain = ty.count == 0 && (self.compiler.ast.typeInfo(declaration).flags & EXTERN_C) != 0;
                if (isPlain) {
                    self.define(type);
                    return `${self.compiler.text(declaration.a)}${space}${name}`;
                }
            },
            Enum => {
                if (self.compiler.isPlainEnum(type)) {
                    self.define(type);
                    return `${self.compiler.text(self.compiler.ast.get(ty.data).a)}${space}${name}`;
                }
            },
            _ => {},
        }
        const text = self.compiler.describe(type);
        const hint = ty.kind == TypeKind.Struct ? ", mark the struct with '@repr(\"C\")'" : "";
        self.compiler.errorAt(node, `${text} has no form in C${hint}`);
        return String.new();
    }

    // Write a struct, union, or enum before its first use.
    private function define(self: &mut Header, type: u32): void {
        if (self.done.set(type, true) != null) { return; }
        const declaration = self.compiler.types.get(type).data;
        const node = self.compiler.ast.get(declaration);
        const name = self.compiler.text(node.a).toString();
        let out = String.new();
        if (node.kind == Kind.Enum) {
            // The width of a C enum varies, so its values are constants.
            out.push(`typedef struct { ${self.compiler.tagType(type)} tag; } ${name};\n`);
            for (const v of 0..self.compiler.fieldCount(type)) {
                const variant = self.compiler.text(self.compiler.variantNode(type, v).a).toString();
                out.push(`#define ${name}_${variant} ((${name}){${self.compiler.discriminant(declaration, v)}})\n`);
            }
        } else {
            out.push(`typedef ${self.compiler.isUnion(type) ? "union" : "struct"} {\n`);
            for (const i of 0..self.compiler.fieldCount(type)) {
                const field = self.compiler.ast.item(node.c, i);
                const label = self.compiler.text(self.compiler.ast.get(field).a).toString();
                const inner = self.compiler.fieldType(type, i);
                out.push(`    ${self.declare(inner, &label, field)};\n`);
            }
            out.push(`} ${name};\n`);
        }
        out.push("\n");
        self.types.push(&out);
    }
}

// Describe the exported C functions of the root module.
export function emitHeader(compiler: &mut Compiler): String {
    let header = Header { compiler: compiler, types: String.new(), done: Map.new() };
    let functions = String.new();
    for (const id of 0..header.compiler.instances.length) {
        const instance = &header.compiler.instances[id];
        if (instance.kind != InstanceKind.Function) { continue; }
        const (node, result, params) = (instance.node, instance.result, instance.parameters.clone());
        const declaration = header.compiler.ast.get(node);
        if (declaration.kind != Kind.Function) { continue; }
        const flags = header.compiler.ast.functionInfo(declaration).flags;
        if ((flags & EXTERN_C) == 0 || (flags & EXPORTED) == 0) { continue; }
        let list = String.new();
        for (const i of 0..params.length) {
            const param = header.compiler.ast.item(declaration.c, i as u32);
            const name = header.compiler.text(header.compiler.ast.get(param).a).toString();
            if (i > 0) { list.push(", "); }
            list.push(header.declare(params[i], &name, param));
        }
        const text = `${header.compiler.text(declaration.a)}(${list.isEmpty() ? "void" : list.asStr()})`;
        functions.push(`${header.declare(result, &text, node)};\n`);
    }
    let out = String.from("// Generated by the DOOM compiler.\n#pragma once\n#include <stdbool.h>\n#include <stdint.h>\n\n");
    out.push("#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n");
    out.push(&header.types);
    out.push("// Call this once before any other function.\nvoid doom_initialize(void);\n");
    out.push(&functions);
    out.push("\n#ifdef __cplusplus\n}\n#endif\n");
    return out;
}
