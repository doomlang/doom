/* START is where the emulated computer puts the program, see tools/bare-metal.sh. */
ENTRY(_start)
SECTIONS {
    . = START;
    .note : { *(.note.pvh) }
    .text : { *(.text.start) *(.text .text.*) }
    .rodata : { *(.rodata .rodata.*) }
    .data : ALIGN(4096) { *(.data .data.*) }
    .bss : { *(.bss .bss.*) *(COMMON) }
    . = ALIGN(16);
    . += 65536;
    stack_end = .;
    /DISCARD/ : { *(.comment*) *(.eh_frame*) }
}
