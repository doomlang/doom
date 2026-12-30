# Set up a stack and the global variables, then enter the DOOM code.
    .section .text.start
    .globl _start
_start:
    csrr t0, mhartid
    bnez t0, park
    la sp, stack_top
    call doom_initialize
    call kernel
park:
    wfi
    j park
