// arch_test.S — trap, interrupt, CSR and PMP rules of the privileged specification.
// Runs on the default build and, assembled with -DSECURE, on the SECURE build.
// Every check has a number n. tohost = 1 when all pass, else bit n+1 is set for
// each check that failed.
    .option norvc
    .equ CLINT, 0x02000000
    .equ BUF,   0x80000100

.macro CHECK n, reg, val          // check n fails unless reg == val
    li   t5, \val
    beq  \reg, t5, 77f
    li   t5, 1 << (\n + 1)
    or   s11, s11, t5
77:
.endm
.macro CHECKA n, reg, sym         // the same with an address
    la   t5, \sym
    beq  \reg, t5, 77f
    li   t5, 1 << (\n + 1)
    or   s11, s11, t5
77:
.endm
.macro TRAPS n, count, cause, code   // \code must trap \count times with \cause, skipping the instruction
    li   s5, 0
    li   s7, 0
    li   s8, \cause
    la   t0, skip
    csrw mtvec, t0
    \code
    la   t0, trap
    csrw mtvec, t0
    CHECK \n, s5, \count
    CHECK \n, s7, 0
.endm

    .section .text.init, "ax"
    .globl _start
_start:
    li   s11, 0
    li   s1, BUF
    li   s0, CLINT
    la   t0, trap
    csrw mtvec, t0

    // 0: CSRs that do not exist, and writes to read-only ones, are illegal
    TRAPS 0, 4, 2, "csrr a0, 0x5C0; csrr a0, 0xC01; csrr a0, 0x7B0; csrw 0xC00, a0"

    // 1: mie has only the three machine interrupt enables
    li   t0, -1
    csrw mie, t0
    csrr a0, mie
    csrw mie, zero
    CHECK 1, a0, 0x888

    // 2: mepc bit 0 is zero; mtvec.MODE reads 0 (direct mode only)
    li   t0, 0x1235
    csrw mepc, t0
    csrr a0, mepc
    CHECK 2, a0, 0x1234
    la   t0, trap
    ori  t0, t0, 1
    csrw mtvec, t0
    csrr a0, mtvec
    CHECKA 2, a0, trap
    la   t0, trap
    csrw mtvec, t0

    // 3: mcycle is writable
    li   t0, 5
    csrw mcycleh, t0
    csrr a0, mcycleh
    CHECK 3, a0, 5

    // 4: an instruction that traps does not count in minstret
    la   t0, three                // a handler of three instructions
    csrw mtvec, t0
    la   t0, 1f
    csrr a0, minstret
    ecall
1:  csrr a1, minstret
    sub  a1, a1, a0
    la   t0, trap
    csrw mtvec, t0
    CHECK 4, a1, 4                // the first csrr and the handler

    // 5: an interrupt that a CSR write enables is taken before the next instruction
    li   t0, 1
    sw   t0, 0(s0)                // msip
    csrwi mie, 8
    la   s6, 1f
    li   s5, 0
    csrsi mstatus, 8
irq5: csrci mstatus, 8
    nop
1:  CHECK 5, s5, 1
    CHECK 5, s2, 0x80000003
    CHECKA 5, s4, irq5

    // 6: the same for MRET
    la   s6, 1f
    li   s5, 0
    li   t0, 0x1880               // MPP = M, MPIE = 1
    csrs mstatus, t0
    la   t0, irq6
    csrw mepc, t0
    mret
    nop
irq6: csrci mstatus, 8
    nop
1:  CHECK 6, s5, 1
    CHECKA 6, s4, irq6

    // 7: a software interrupt comes before a timer interrupt
    li   t0, 0x4000
    add  t0, t0, s0
    sw   zero, 0(t0)
    sw   zero, 4(t0)              // mtimecmp = 0: pending
    li   t1, 0x88
    csrw mie, t1
    la   s6, 1f
    csrsi mstatus, 8
    nop
    nop
1:  CHECK 7, s2, 0x80000003
    csrw mie, zero
    csrci mstatus, 8
    li   t1, -1
    sw   t1, 4(t0)
    sw   zero, 0(s0)

    // 8: WFI is legal in M-mode, a compressed shift by zero is a HINT
    TRAPS 8, 0, 2, "wfi; .half 0x0502, 0x0001"

    // 9: reserved encodings are illegal: OP funct7=0x20 funct3=1, SYSTEM funct3=4,
    //    FENCE funct3=2, ECALL with rd != 0, a load with funct3=3
    TRAPS 9, 5, 2, ".word 0x40b51533, 0x34054573, 0x0000200f, 0x000000f3, 0x0004b783"

#ifdef SECURE
    li   t0, 4
    csrw 0x747, t0                // mseccfg.RLB: locked rules stay changeable
    // rule 0: the word BUF+4 is locked, no access; M-mode may use all the rest
    li   t0, (BUF + 4) >> 2
    csrw pmpaddr0, t0
    li   t0, 0x90                 // L, NA4, no permission
    csrw pmpcfg0, t0

    // 10, 11: an access over two words faults when only the second word is denied;
    // mtval is that word, and nothing has been written
    li   t0, 0x11223344
    sw   t0, 0(s1)
    la   s6, 1f
    li   s5, 0
    lw   a0, 2(s1)
1:  CHECK 10, s5, 1
    CHECK 10, s2, 5
    CHECK 10, s3, BUF + 4
    la   s6, 1f
    li   s5, 0
    sw   zero, 2(s1)
1:  CHECK 11, s5, 1
    CHECK 11, s2, 7
    CHECK 11, s3, BUF + 4
    lw   a0, 0(s1)
    CHECK 11, a0, 0x11223344

    // 12: an illegal load format traps as illegal, whatever its address
    la   s6, 1f
    addi a1, s1, 4
    .word 0x0005b783              // funct3 = 3, address BUF+4
1:  CHECK 12, s2, 2
    CHECK 12, s3, 0x0005b783

    // 13: an instruction over two words of which only the second may not be executed
    la   t0, cross + 2
    srli t0, t0, 2
    csrw pmpaddr0, t0
    la   s6, 1f
    li   s5, 0
    li   a0, 0
    j    cross
1:  CHECK 13, s5, 1
    CHECK 13, s2, 1
    CHECKA 13, s3, cross + 2
    CHECK 13, a0, 0

    // 14: a divide that may not be executed leaves nothing behind in the divider
    la   t0, badiv
    srli t0, t0, 2
    csrw pmpaddr0, t0
    la   t0, mulh
    csrw mtvec, t0
    li   a1, 1000
    li   a2, 7
    j    badiv
mulback: la t0, trap
    csrw mtvec, t0
    CHECK 14, a0, 7000
    csrw pmpcfg0, zero

    // 15: pmpcfg: reserved bits read 0 and W without R is not stored
    li   t0, 0x62
    csrw pmpcfg0, t0
    csrr a0, pmpcfg0
    CHECK 15, a0, 0
    csrw pmpcfg0, zero

    // 16: a locked TOR rule also locks the address below it; without RLB
    li   t0, 0x0C000000           // unused addresses
    csrw pmpaddr4, t0
    li   t0, 0x0D000000
    csrw pmpaddr5, t0
    li   t0, 0x8800               // rule 5: L, TOR
    csrw pmpcfg1, t0
    csrw 0x747, zero              // RLB can be cleared, and stays clear
    li   t0, 0x0B000000
    csrw pmpaddr4, t0
    csrr a0, pmpaddr4
    CHECK 16, a0, 0x0C000000

    // 17: rules 8 to 15 do not exist: they read 0
    li   t0, -1
    csrw pmpaddr8, t0
    csrw pmpcfg2, t0
    csrr a0, pmpaddr8
    csrr a1, pmpcfg2
    or   a0, a0, a1
    CHECK 17, a0, 0

    // User mode may use everything
    li   t0, -1
    csrw pmpaddr0, t0
    li   t0, 0x1f
    csrw pmpcfg0, t0

    // 18: in U-mode machine interrupts are enabled whatever mstatus.MIE says
    li   t0, 1
    sw   t0, 0(s0)
    csrwi mie, 8
    la   s6, 1f
    li   s5, 0
    li   t0, 0x1888
    csrc mstatus, t0
    la   t0, user18
    csrw mepc, t0
    mret
user18: nop
    nop
    ecall
1:  CHECK 18, s2, 0x80000003
    CHECKA 18, s4, user18
    sw   zero, 0(s0)
    csrw mie, zero

    // 19: WFI in U-mode is legal, and illegal with mstatus.TW = 1
    la   s6, 1f
    li   t0, 0x201800
    csrc mstatus, t0
    la   t0, user19
    csrw mepc, t0
    mret
1:  CHECK 19, s2, 8
    la   s6, 1f
    li   t0, 0x1800
    csrc mstatus, t0
    li   t0, 0x200000
    csrs mstatus, t0
    la   t0, user19
    csrw mepc, t0
    mret
user19: wfi
    ecall
1:  CHECK 19, s2, 2

    // 20: U-mode cannot read the counters (mcounteren is zero)
    csrr a0, mcounteren
    CHECK 20, a0, 0
    la   s6, 1f
    li   t0, 0x1800
    csrc mstatus, t0
    la   t0, user20
    csrw mepc, t0
    mret
user20: rdcycle a0
    ecall
1:  CHECK 20, s2, 2
#endif

    li   t0, 0x20000000           // tohost
    li   t1, 1
    beqz s11, 1f
    mv   t1, s11
1:  sw   t1, 0(t0)
2:  j    2b

    .balign 4
trap:                             // records the trap and returns in M-mode at s6
    csrr s2, mcause
    csrr s3, mtval
    csrr s4, mepc
    addi s5, s5, 1
    csrw mepc, s6
    li   t6, 0x80
    csrc mstatus, t6
    li   t6, 0x1800
    csrs mstatus, t6
    mret
    .balign 4
skip:                             // counts, compares the cause with s8, skips four bytes
    addi s5, s5, 1
    csrr t6, mcause
    beq  t6, s8, 1f
    li   s7, 1
1:  csrr t6, mepc
    addi t6, t6, 4
    csrw mepc, t6
    mret
    .balign 4
three: csrw mepc, t0
    nop
    mret
#ifdef SECURE
    .balign 4
mulh: mul a0, a1, a2
    la   t0, mulback
    csrw mepc, t0
    mret
    .balign 4
badiv: div a3, a1, a2
    j    mulback
    .option rvc
    .balign 4
    c.nop
cross: .word 0x00100513           // li a0, 1 at an address that is 2 modulo 4
    c.nop
    .option norvc
    j    mulback
#endif
