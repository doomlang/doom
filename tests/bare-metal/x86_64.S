// Starts with 32 bits, switches to 64, then enters the DOOM code.
.section .note.pvh, "a", @note
.long 4, 4, 18
.asciz "Xen"
.long _start
.section .text.start, "ax"
.code32
.global _start
_start:
    mov $stack_end, %esp
    mov $l4, %edi
    mov $l3 + 3, %eax
    mov %eax, (%edi)
    mov $l3, %edi
    mov $l2 + 3, %eax
    mov %eax, (%edi)
    mov $l2, %edi
    mov $0x83, %eax
    mov $512, %ecx
1:  mov %eax, (%edi)
    add $0x200000, %eax
    add $8, %edi
    loop 1b
    mov $0x620, %eax
    mov %eax, %cr4
    mov $l4, %eax
    mov %eax, %cr3
    mov $0xC0000080, %ecx
    rdmsr
    or $0x100, %eax
    wrmsr
    mov $0x80000013, %eax
    mov %eax, %cr0
    lgdt gdtr
    ljmp $8, $long
.code64
long:
    mov $16, %ax
    mov %ax, %ds
    mov %ax, %ss
    mov %ax, %es
    mov $stack_end, %rsp
    call doom_initialize
    call kernel
    jmp shutdown
.global shutdown
shutdown:
    mov $0x604, %dx
    mov $0x2000, %ax
    out %ax, %dx
    hlt
.global put
put:
    mov %edi, %eax
    mov $0x3F8, %dx
    out %al, %dx
    ret
.balign 8
gdt: .quad 0, 0x00AF9A000000FFFF, 0x00CF92000000FFFF
gdtr: .word 23
.long gdt
.bss
.balign 4096
l4: .skip 4096
l3: .skip 4096
l2: .skip 4096
