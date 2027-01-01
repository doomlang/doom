"""Show DOOM values in gdb and lldb.

    gdb  -x tools/debugger.py build/app
    lldb -o "command script import tools/debugger.py" build/app

Build without --release. Breakpoints use source positions, such as
`break main.dm:12`, and variables and fields keep their names.
"""

import re

try:
    import gdb
except ImportError:
    gdb = None

LIMIT = 100
TEXT_LIMIT = 4096


def kind_of(name):
    """What a type is, from its name. Programs that went through C have names
    such as `T12_Vector_i32`."""
    name = name or ""
    through_c = re.match(r"^T\d+_(.*)$", name)
    if through_c:
        name = through_c.group(1).replace("_", "<", 1)
    if name in ("str", "doom_str"):
        return "str"
    if name == "String":
        return "String"
    if name.startswith("[]"):
        return "slice"
    base = name.split("<", 1)[0]
    return base if "<" in name and base in ("Vector", "Map", "Set") else None


# gdb


def gdb_text(pointer, length):
    length = int(length)
    data = gdb.selected_inferior().read_memory(int(pointer), min(length, TEXT_LIMIT)) if length else b""
    return bytes(data).decode("utf-8", "replace")


class Text:
    def __init__(self, pointer, length):
        self.pointer, self.length = pointer, length

    def to_string(self):
        return gdb_text(self.pointer, self.length)

    def display_hint(self):
        return "string"


class Items:
    def __init__(self, name, pointer, length):
        self.name, self.pointer, self.length = name, pointer, int(length)

    def to_string(self):
        return "%s of %d" % (self.name, self.length)

    def children(self):
        for i in range(min(self.length, LIMIT)):
            yield "[%d]" % i, (self.pointer + i).dereference()

    def display_hint(self):
        return "array"


class Entries:
    def __init__(self, value, is_set):
        self.value, self.is_set = value, is_set
        self.entries = (value["items"] if is_set else value)["entries"]

    def to_string(self):
        return "%s of %d" % ("Set" if self.is_set else "Map", int(self.value["length"]))

    def children(self):
        shown = 0
        for i in range(int(self.entries["length"])):
            entry = (self.entries["data"] + i).dereference()
            if str(entry["tag"]) != "Some" or shown == LIMIT:
                continue
            shown += 1
            yield "k%d" % i, entry["Some"]["value"]["key"]
            if not self.is_set:
                yield "v%d" % i, entry["Some"]["value"]["value"]

    def display_hint(self):
        return "array" if self.is_set else "map"


class Variant:
    def __init__(self, value):
        self.name = str(value["tag"])
        self.fields = value[self.name] if gdb.types.has_field(value.type.strip_typedefs(), self.name) else None
        self.is_nullable = (value.type.name or "").endswith(" | null")

    def to_string(self):
        if self.is_nullable:
            # The value looks like itself.
            return "null" if self.fields is None or self.name == "None" else self.fields["value"]
        return self.name

    def children(self):
        if self.fields is not None and not self.is_nullable:
            for field in self.fields.type.strip_typedefs().fields():
                yield field.name, self.fields[field]


def gdb_printer(value):
    type = value.type.strip_typedefs()
    if type.code == gdb.TYPE_CODE_UNION and type.fields() and type.fields()[0].name == "tag":
        return Variant(value)
    if type.code != gdb.TYPE_CODE_STRUCT:
        return None
    kind = kind_of(value.type.name if value.type.name == "doom_str" else type.tag)
    if kind == "str":
        return Text(value["ptr"], value["len" if value.type.name == "doom_str" else "length"])
    if kind == "String":
        return Text(value["data"], value["length"])
    if kind == "Vector":
        return Items("Vector", value["data"], value["length"])
    if kind == "slice":
        return Items("slice", value["ptr"], value["length"])
    if kind in ("Map", "Set") and not type.tag.startswith("T"):
        return Entries(value, kind == "Set")
    return None


if gdb:
    import gdb.types

    gdb.pretty_printers.append(gdb_printer)


# lldb


def member(value, *names):
    for name in names:
        value = value.GetChildMemberWithName(name)
    return value.GetNonSyntheticValue()


def lldb_text(value, pointer, length):
    count = member(value, length).GetValueAsUnsigned()
    if count == 0:
        return '""'
    import lldb

    data = value.GetProcess().ReadMemory(member(value, pointer).GetValueAsUnsigned(), min(count, TEXT_LIMIT), lldb.SBError())
    return '"%s"' % (data or b"").decode("utf-8", "replace")


def structure(value):
    value = value.GetNonSyntheticValue()
    return value.Dereference().GetNonSyntheticValue() if value.GetType().IsPointerType() else value


def lldb_str(value, _):
    value = structure(value)
    return lldb_text(value, "ptr", "length" if member(value, "length").IsValid() else "len")


def lldb_string(value, _):
    return lldb_text(structure(value), "data", "length")


def lldb_count(value, _):
    value = structure(value)
    name = value.GetType().GetUnqualifiedType().GetName()
    return "%s of %d" % (kind_of(name), member(value, "length").GetValueAsUnsigned())


def variant_name(value):
    return member(value, "tag").GetValue() or "?"


def is_nullable(value):
    return value.GetType().GetUnqualifiedType().GetName().endswith(" | null")


def lldb_variant(value, _):
    value = structure(value)
    name = variant_name(value)
    if not is_nullable(value):
        return name
    if name != "Some":
        return "null"
    content = value.GetChildMemberWithName("Some").GetChildMemberWithName("value")
    return content.GetSummary() or content.GetValue() or ""


def is_variant(type, _):
    import lldb

    return type.GetTypeClass() == lldb.eTypeClassUnion and type.GetFieldAtIndex(0).GetName() == "tag"


class Children:
    """The parts of a value, as a list that each kind of value fills."""

    def __init__(self, value, _):
        self.value = value
        self.items = []

    def update(self):
        self.items = []
        value = structure(self.value)
        if value.IsValid():
            self.fill(value)
        return False

    def num_children(self):
        return len(self.items)

    def has_children(self):
        return bool(self.items)

    def get_child_index(self, name):
        names = [item.GetName() for item in self.items]
        return names.index(name) if name in names else -1

    def get_child_at_index(self, index):
        return self.items[index] if 0 <= index < len(self.items) else None


class LldbItems(Children):
    def fill(self, value):
        data = member(value, "data")
        data = data if data.IsValid() else member(value, "ptr")
        element = data.GetType().GetPointeeType()
        for index in range(min(member(value, "length").GetValueAsUnsigned(), LIMIT)):
            address = data.GetValueAsUnsigned() + index * element.GetByteSize()
            self.items.append(value.CreateValueFromAddress("[%d]" % index, address, element))


class LldbEntries(Children):
    def fill(self, value):
        is_set = member(value, "items").IsValid()
        entries = member(value, "items", "entries") if is_set else member(value, "entries")
        data = member(entries, "data")
        element = data.GetType().GetPointeeType()
        for index in range(member(entries, "length").GetValueAsUnsigned()):
            if len(self.items) == LIMIT:
                return
            address = data.GetValueAsUnsigned() + index * element.GetByteSize()
            place = value.CreateValueFromAddress("entry", address, element).GetNonSyntheticValue()
            if variant_name(place) != "Some":
                continue
            entry = member(place, "Some", "value")
            part = member(entry, "key") if is_set else entry
            self.items.append(part.Clone("[%d]" % len(self.items)))


class LldbVariant(Children):
    def fill(self, value):
        name = variant_name(value)
        fields = member(value, name)
        if is_nullable(value):
            # The value looks like itself.
            fields = fields.GetChildMemberWithName("value")
            if kind_of(fields.GetType().GetName()) in ("str", "String"):
                return
        if fields.IsValid() and name != "None":
            for index in range(fields.GetNumChildren()):
                self.items.append(fields.GetChildAtIndex(index))


def __lldb_init_module(debugger, _):
    def run(command):
        debugger.HandleCommand(command.replace("@", __name__ + "."))

    run("type format add -f u u8")
    run("type format add -f d i8")
    for name in ("str", "doom_str"):
        run("type summary add -F @lldb_str %s" % name)
    run('type summary add -F @lldb_string -x "^(T[0-9]+_)?String$"')
    lists = '-x "^(Vector<|T[0-9]+_Vector_|\\[\\])"'
    run("type synthetic add -l @LldbItems " + lists)
    run("type summary add -e -F @lldb_count " + lists)
    tables = '-x "^(Map|Set)<"'
    run("type synthetic add -l @LldbEntries " + tables)
    run("type summary add -e -F @lldb_count " + tables)
    run("type synthetic add -l @LldbVariant --recognizer-function @is_variant")
    run("type summary add -e -F @lldb_variant --recognizer-function @is_variant")
