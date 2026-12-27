# mtval after an illegal instruction: the instruction bits or 0. 0x30000: LD encoding with a data address that the
# PMP denies (0xa644b783), 0x30004: SD encoding, 0x30008: reserved compressed encoding 0x9c7d.
.option norvc
.globl _start
_start: la t0, handler; csrw mtvec, t0; li s1, 0x30600; li s0, 0x30000
        li t0, 0x30064 >> 2; csrw pmpaddr1, t0; li t0, 0x9000; csrs pmpcfg0, t0; nop; nop
        .word 0xa644b783                # ld a5, -1436(s1): 0x30064
        mv s2, a0
        .word 0xa694b223 & 0xfffff07f | 0x200 # sd s1, -1436(s1)
        mv s3, a0
.option rvc
        .half 0x9c7d
        c.nop
.option norvc
        mv s4, a0; sw s2, 0(s0); sw s3, 4(s0); sw s4, 8(s0); li t1, 1; sw t1, 12(s0)
1:      j 1b
.balign 4
handler: csrr a0, mtval; csrr t3, mepc; addi t3, t3, 4; csrw mepc, t3; mret
