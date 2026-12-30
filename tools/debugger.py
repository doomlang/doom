"""Show DOOM values in gdb and lldb.

    gdb  -x tools/debugger.py build/app
    lldb -o "command script import tools/debugger.py" build/app

Build without --release. Breakpoints use source positions, such as
`break main.dm:12`, and variables and fields keep their names.
"""

try:
    import gdb
except ImportError:
    gdb = None

LIMIT = 100

if gdb:
    def text(pointer, length):
        data = gdb.selected_inferior().read_memory(int(pointer), min(int(length), 4096)) if int(length) else b""
        return bytes(data).decode("utf-8", "replace")

    class Text:
        def __init__(self, pointer, length):
            self.pointer, self.length = pointer, length

        def to_string(self):
            return text(self.pointer, self.length)

        def display_hint(self):
            return "string"

    class Items:
        def __init__(self, name, value):
            self.name, self.value = name, value

        def to_string(self):
            return "%s of %d" % (self.name, int(self.value["length"]))

        def children(self):
            for i in range(min(int(self.value["length"]), LIMIT)):
                yield "[%d]" % i, (self.value["data"] + i).dereference()

        def display_hint(self):
            return "array"

    def printer(value):
        name = value.type.strip_typedefs().tag or ""
        alias = value.type.name or ""
        if alias == "doom_str":
            return Text(value["ptr"], value["len"])
        base = name.split("_", 1)[1] if name.startswith("T") and "_" in name else ""
        if base == "String":
            return Text(value["data"], value["length"])
        if base.startswith("Vector_"):
            return Items("Vector", value)
        return None

    gdb.pretty_printers.append(printer)


def lldb_text(value, pointer, length):
    count = value.GetChildMemberWithName(length).GetValueAsUnsigned()
    address = value.GetChildMemberWithName(pointer).GetValueAsUnsigned()
    if count == 0:
        return '""'
    import lldb
    data = value.GetProcess().ReadMemory(address, min(count, 4096), lldb.SBError())
    return '"%s"' % (data or b"").decode("utf-8", "replace")


def lldb_str(value, _):
    return lldb_text(value.GetNonSyntheticValue(), "ptr", "len")


def lldb_string(value, _):
    return lldb_text(value.GetNonSyntheticValue(), "data", "length")


class LldbVector:
    def __init__(self, value, _):
        self.value = value

    def update(self):
        self.data = self.value.GetChildMemberWithName("data")
        self.length = self.value.GetChildMemberWithName("length").GetValueAsUnsigned()

    def num_children(self):
        return min(self.length, LIMIT)

    def get_child_at_index(self, index):
        element = self.data.GetType().GetPointeeType()
        address = self.data.GetValueAsUnsigned() + index * element.GetByteSize()
        return self.value.CreateValueFromAddress("[%d]" % index, address, element)


def __lldb_init_module(debugger, _):
    run = debugger.HandleCommand
    run("type summary add -F %s.lldb_str doom_str" % __name__)
    run('type summary add -F %s.lldb_string -x "^T[0-9]+_String$"' % __name__)
    run('type synthetic add -l %s.LldbVector -x "^T[0-9]+_Vector_"' % __name__)
    run('type summary add -e -s "Vector of ${svar%#}" -x "^T[0-9]+_Vector_"')
