# 0019 Carry C linkage in native link IR

The DOOM frontend can hand checked scalar C imports and exports to the
host native driver using `doom emit --kind link-ir` and `doom build FILE.dli`.
Native link IR has a distinct `DLI\0` magic and uses the versioned register
stream of DVM starting with version 17. Each function has a one-byte ABI tag
after its name. Tags 0, 1, and 2 represent DOOM, C import, and C export.
Imported functions have parameter registers and no body. Link inputs are
provided to the native driver separately. The driver can also generate a
C header from the checked IR with \`doom emit --kind c-header FILE.dli\`.

The native reader verifies the stream and checks scalar signatures and
conflicting C symbol declarations. The portable stream retains its current
format. It rejects foreign imports and represents C export bodies as
ordinary DOOM functions. The VM accepts only portable streams.
