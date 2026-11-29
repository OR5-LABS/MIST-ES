# ============================================================================
# sw/cov_closure_test.S — Targeted RTL Coverage-Closure Program for MIST-ES
# Exercises CSRs, CLINT interrupts, MPRV, Smepmp MML & TOR, DIV overflow,
# and illegal instruction decode branches cleanly under trap handling.
# ============================================================================
.section .text
.globl _start
_start:
    # 1. Set mtvec to trap_handler
    la      t0, trap_handler
    csrw    mtvec, t0

    # 2. Read all machine & user-alias CSRs (covers mist_es_csr.sv read mux)
    csrr    t0, mcycle
    csrr    t0, mcycleh
    csrr    t0, minstret
    csrr    t0, minstreth
    csrr    t0, instret         # 0xC02
    csrr    t0, instreth        # 0xC82
    csrr    t0, mvendorid
    csrr    t0, marchid
    csrr    t0, mhartid

    # 3. Write CSRs (minstret, minstreth, mcause, mtval, read-only mvendorid)
    li      t0, 0x100
    csrw    minstret, t0
    csrw    minstreth, zero
    li      t0, 0x12345678
    csrw    mcause, t0
    csrw    mtval, t0
    csrw    mvendorid, t0       # read-only -> default branch

    # 4. DIV/REM signed overflow: 0x80000000 / -1 (covers mist_es_muldiv.sv)
    li      t0, 0x80000000
    li      t1, -1
    div     t2, t0, t1
    rem     t3, t0, t1

    # 5. CLINT MMIO & Timer/Software Interrupts (covers mist_es_soc.sv + csr irq_cause + core next_pc)
    li      s0, 0x02000000      # CLINT base
    li      t1, 0x0200BFF8
    lw      t0, 0(t1)           # read mtime_lo
    # Set mtimecmp far in future first, then 0 to trigger MTIP
    li      t1, 0x02004000
    sw      zero, 4(t1)         # mtimecmp_hi = 0
    sw      zero, 0(t1)         # mtimecmp_lo = 0 -> MTIP=1
    # Enable MTIE (bit 7) and MIE (bit 3)
    li      t0, (1 << 7)
    csrw    mie, t0
    li      t0, (1 << 3)
    csrs    mstatus, t0
    nop
    nop
    # Now trigger MSIP (software interrupt)
    li      t0, (1 << 3)
    csrw    mie, t0             # MSIE=1, MTIE=0
    sw      t0, 0(s0)           # msip = 1 -> MSIP=1
    li      t0, (1 << 3)
    csrs    mstatus, t0
    nop
    nop
    # Disable interrupts and clear msip
    csrw    mie, zero
    sw      zero, 0(s0)

    # 6. Execute illegal instruction encodings (covers mist_es_decode.sv illegal branches)
    .word   0x00007003          # OP_LOAD invalid funct3=7
    .word   0x00007023          # OP_STORE invalid funct3=7
    .word   0x00002063          # OP_BRANCH invalid funct3=2
    .word   0x00001067          # OP_JALR invalid funct3=1
    .word   0x02001013          # OP_OP_IMM SLLI invalid funct7=1
    .word   0x02005013          # OP_OP_IMM SRLI invalid funct7=1
    .word   0x04000033          # OP_OP invalid funct7=2
    .word   0x00004073          # OP_SYSTEM invalid funct3=4
    .word   0x0000200F          # OP_FENCE invalid funct3=2
    .word   0x0000007F          # Unknown opcode 0x7F

    # 7. Check if SECURE mode; test MPRV + TOR + MML
    # First configure Region 0 as NAPOT covering IMEM (0x00000000..0x00007FFF, 32KB)
    # Under MML, L=1,X=1,W=0,R=1 (0x9D = L|NAPOT|X|R) = M-mode RX!
    li      t0, 0x0FFF          # NAPOT 32KB at 0x00000000: (0 >> 2) | (0x1000 - 1) = 0x0FFF
    csrw    pmpaddr0, t0
    # Configure TOR bounds in pmpaddr1..2 (0x80000000..0x80008000)
    li      t0, (0x80000000 >> 2)
    csrw    pmpaddr1, t0
    li      t0, (0x80008000 >> 2)
    csrw    pmpaddr2, t0
    # Region 0 = 0x9D (L=1, A=NAPOT(11), X=1, W=0, R=1) -> M-mode RX
    li      t0, 0x9D
    csrw    pmpcfg0, t0
    # Set RLB=1 (bit 2) and MML=1 (bit 0) in mseccfg (0x747)
    li      t0, 5
    csrw    0x747, t0
    # Sweep pmpcfg0 region 2 (byte 2) across all 16 {L, R, W, X} combinations with A=TOR (0x08)
    li      s1, 0
    li      s2, 16
    li      s3, 0x80001000
sweep_mml:
    andi    t0, s1, 7
    ori     t0, t0, 0x08        # A = TOR
    andi    t1, s1, 8
    beqz    t1, 1f
    ori     t0, t0, 0x80        # L bit
1:
    slli    t0, t0, 16          # region 2 = byte 2 of pmpcfg0
    ori     t0, t0, 0x9D        # keep region 0 = M-mode RX
    csrw    pmpcfg0, t0
    lw      t2, 0(s3)
    addi    s1, s1, 1
    blt     s1, s2, sweep_mml

    # Restore region 2 to shared M/U RW (0x1E = A=NAPOT or TOR L=0,X=0,W=1,R=1 -> under MML: L=0,W=1,R=1 = M/U RW = 0x0B)
    li      t0, (0x0B << 16) | 0x9D
    csrw    pmpcfg0, t0
    # Test MPRV (mstatus[17]=1, MPP=00 U-mode) data load
    li      t0, (1 << 17)
    csrs    mstatus, t0
    lw      t2, 0(s3)
    csrc    mstatus, t0

    # Done -> tohost = 1
    li      t0, 0x20000000
    li      t1, 1
    sw      t1, 0(t0)
2:  j       2b

.align 2
trap_handler:
    csrr    t4, mcause
    # Check if interrupt (MSB set)
    bltz    t4, is_irq
    # Exception: advance mepc by 4 (all test instructions here are 32-bit)
    csrr    t5, mepc
    addi    t5, t5, 4
    csrw    mepc, t5
    mret
is_irq:
    # Clear MTIE/MSIE and CLINT msip so we don't re-enter
    csrw    mie, zero
    li      t5, 0x02000000
    sw      zero, 0(t5)
    mret
