// Sets up a stack, floats, and memory, then enters the DOOM code.
.section .text.start, "ax"
.global _start
_start:
    ldr x0, =stack_end
    mov sp, x0
    mov x1, #(3 << 20)
    msr cpacr_el1, x1
    ldr x0, =table
    mov x1, #0x401            // device memory, 1 GB at 0
    orr x1, x1, #(1 << 2)
    str x1, [x0]
    ldr x1, =0x40000701       // normal memory, 1 GB at 1 GB
    str x1, [x0, #8]
    ldr x1, =0x00ff           // kind 0 is normal, kind 1 a device
    msr mair_el1, x1
    ldr x1, =0x280803519      // 39 bits of addresses
    msr tcr_el1, x1
    msr ttbr0_el1, x0
    dsb sy
    isb
    mrs x1, sctlr_el1
    orr x1, x1, #1
    orr x1, x1, #(1 << 2)
    msr sctlr_el1, x1
    isb
    bl doom_initialize
    bl kernel
    b shutdown
.global shutdown
shutdown:
    ldr x0, =0x84000008
    hvc #0
    b .

.global put
put:
    mov x1, #0x09000000
    strb w0, [x1]
    ret

.bss
.balign 4096
table: .skip 4096
