# SECURE=1. As pmp_stale.S, for the other CSRs that change what the PMP allows, and for an instruction fetch.
# Results: 0x30000 mstatus.MPRV, 0x30004 pmpaddr, 0x30008 fetch after pmpcfg, 0x30010 mseccfg.MMWP. Each must be 1 (trap).
.option norvc
.globl _start
_start: la t0, handler; csrw mtvec, t0; li s1, 0x30000; li a0, 0
        li t0, 0x3FFF; csrw pmpaddr6, t0; li t0, -1; csrw pmpaddr7, t0; li t0, 0x30007; srli t0, t0, 2; csrw pmpaddr5, t0
        li t0, 0x1F9F1F17; csrw pmpcfg1, t0        # 6: code, locked; 4, 5, 7: see below
        li t0, 0x30088 >> 2; csrw pmpaddr4, t0
        li t0, 0x30064 >> 2; csrw pmpaddr1, t0; li t0, 0x30100 >> 2; csrw pmpaddr2, t0
        li t0, 0x101000; csrs pmpcfg0, t0                                         # 1, 2: one word, no permission
        li t0, 0x1800; csrc mstatus, t0; li t1, 0x20000
        csrs mstatus, t1                # data accesses now as U-mode
        lw a4, 0x66(s1)                 # first word 0x30064 denied for U
        csrc mstatus, t1
        mv s2, a0; li a0, 0
        li t0, 0x1800; csrc mstatus, t0; csrs mstatus, t1; li t2, 0x30074 >> 2; nop; nop
        csrw pmpaddr2, t2
        lw a4, 0x76(s1)                 # first word 0x30074 denied for U since the last instruction
        csrc mstatus, t1
        mv s3, a0; li a0, 0
        la s11, after; la t0, victim; srli t0, t0, 2; csrw pmpaddr3, t0; li t0, 0x90000000
.option rvc
.balign 4
        c.nop
.option norvc
        csrs pmpcfg0, t0
victim: addi a5, a5, 1                  # its first half is in the word that lost X
        nop; nop
.option rvc
.balign 4
after:  c.nop; c.nop
.option norvc
        mv s4, a0; li a0, 0
        li t0, 0xC007; csrw pmpaddr5, t0; li t0, 0x9F1F17; csrw pmpcfg1, t0; li t0, 2; nop; nop   # 5: 0x30000..0x3003F; 7: off
        csrs 0x747, t0                  # MMWP: M-mode needs a matching rule from now on
        lw a4, 0x86(s1)                 # 0x30084: no rule, 0x30088: allowed
        sw s2, 0(s1); sw s3, 4(s1); sw s4, 8(s1); sw a0, 16(s1); li t1, 1; sw t1, 12(s1)
1:      j 1b
.balign 4
handler: addi a0, a0, 1; csrr t3, mcause; li t4, 1; beq t3, t4, 2f; csrr t3, mepc; addi t3, t3, 4; csrw mepc, t3; mret
2:      csrw mepc, s11; mret
