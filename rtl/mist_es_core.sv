// ============================================================================
// mist_es_core.sv — RV32IM, MULTI-CYCLE (non-pipelined) area-optimized core.
//
// MIST-ES is a tiny, area-optimized core: one instruction
// at a time through a small FSM — no pipeline, no forwarding, no hazard logic.
// It trades throughput for minimal area and trivially-provable correctness, and
// uses pre-verified leaf cells (ALU, multiply/divide, register file,
// CSR file).
//
//   FETCH -> EXEC -> { (alu/branch/jump/store/csr/system) -> FETCH
//                      (load)   -> LOAD -> FETCH
//                      (muldiv) -> MD   -> FETCH }
//
// S_FETCH also reads the registers, with the register numbers taken directly from the
// arriving instruction: S_EXEC starts from registered operands. The instruction before has
// finished by then: its result, registered, is written to the register file in the first half
// of S_FETCH, and the operands are read in the second half. There is nothing to forward.
// The memories are read synchronously: address in one cycle, data in the next. An
// instruction presents the address of the next one in its last cycle, so a read costs no
// extra state. Traps, MRET, interrupts and reset go through REQ, which presents pc.
// With SECURE=1 loads and stores have one more state (MEM) for the PMP check, from registers.
//
// Verified against the golden RV32IM ISA model.
// ============================================================================
`include "mist_es_pkg.sv"

module mist_es_core
  import mist_es_pkg::*;
#(
  parameter logic [XLEN-1:0] RESET_PC = 32'h0000_0000,
  // SECURE=1 adds User mode + 8-region PMP for M/U memory isolation.
  // Default 0 keeps the minimal machine-mode-only footprint (byte-identical).
  parameter bit SECURE = 1'b0
)(
  input  logic              clk,
  input  logic              rst,
  // Synchronous memory ports. A cycle with imem_en or dmem_re = 1 presents a read address; the
  // data is used in the next cycle. dmem_we writes dmem_wdata at the end of its cycle.
  output logic [XLEN-1:0]   imem_addr,
  output logic              imem_en,
  input  logic [XLEN-1:0]   imem_rdata,
  output logic [XLEN-1:0]   dmem_addr,
  output logic              dmem_re,
  output logic              dmem_we,
  output logic [3:0]        dmem_be,
  output logic [XLEN-1:0]   dmem_wdata,
  input  logic [XLEN-1:0]   dmem_rdata,
  // interrupt pending lines (from CLINT/PLIC); tie 0 if unused
  input  logic              irq_timer,
  input  logic              irq_soft,
  input  logic              irq_ext,
  // wait states: 1 = the memory has not finished the reads and writes presented before. The core
  // waits, presents nothing new, and takes read data in the first cycle with mem_stall = 0.
  input  logic              mem_stall,
  output logic              retire_valid,
  output logic [XLEN-1:0]   retire_pc,
  output logic [XLEN-1:0]   retire_instr,
  output logic              retire_rd_we,
  output logic [4:0]        retire_rd,
  output logic [XLEN-1:0]   retire_rd_val,
  // ---- RISC-V external debug (tie haltreq / ar_valid = 0 if no DM) ---------
  input  logic              dbg_haltreq,    // request entry to debug mode
  input  logic              dbg_resumereq,  // pulse: resume from debug
  output logic              dbg_halted,     // core is halted in debug mode
  input  logic              dbg_ar_valid,   // DM Access-Register request
  input  logic              dbg_ar_write,   // 1 = write, 0 = read
  input  logic              dbg_ar_csr,     // 1 = CSR access, 0 = GPR access
  input  logic [11:0]       dbg_ar_regno,   // GPR number (0-31) or CSR address
  input  logic [XLEN-1:0]   dbg_ar_wdata,
  output logic [XLEN-1:0]   dbg_ar_rdata,
  output logic              dbg_ar_done     // 1-cycle completion pulse
`ifdef RISCV_FORMAL
  ,
  // RISC-V Formal Interface (riscv-formal). Sampled when rvfi_valid=1. Lets the
  // standard riscv-formal checker prove ISA conformance.
  // Enabled only under -DRISCV_FORMAL (no synthesis cost).
  output logic              rvfi_valid,
  output logic [63:0]       rvfi_order,
  output logic [31:0]       rvfi_insn,
  output logic              rvfi_trap,
  output logic              rvfi_halt,
  output logic              rvfi_intr,
  output logic [1:0]        rvfi_mode,
  output logic [1:0]        rvfi_ixl,
  output logic [4:0]        rvfi_rs1_addr,
  output logic [4:0]        rvfi_rs2_addr,
  output logic [XLEN-1:0]   rvfi_rs1_rdata,
  output logic [XLEN-1:0]   rvfi_rs2_rdata,
  output logic [4:0]        rvfi_rd_addr,
  output logic [XLEN-1:0]   rvfi_rd_wdata,
  output logic [XLEN-1:0]   rvfi_pc_rdata,
  output logic [XLEN-1:0]   rvfi_pc_wdata,
  output logic [XLEN-1:0]   rvfi_mem_addr,
  output logic [3:0]        rvfi_mem_rmask,
  output logic [3:0]        rvfi_mem_wmask,
  output logic [XLEN-1:0]   rvfi_mem_rdata,
  output logic [XLEN-1:0]   rvfi_mem_wdata
`endif
);
  localparam logic [3:0] S_FETCH  = 4'd0;
  localparam logic [3:0] S_EXEC   = 4'd1;
  localparam logic [3:0] S_LOAD   = 4'd2;
  localparam logic [3:0] S_MD     = 4'd3;
  localparam logic [3:0] S_FETCH2 = 4'd4;
  localparam logic [3:0] S_LOAD2  = 4'd5;
  localparam logic [3:0] S_STORE2 = 4'd6;
  localparam logic [3:0] S_HALTED = 4'd7;
  localparam logic [3:0] S_REQ    = 4'd8;    // present pc to the instruction memory
  // SECURE=1 only
  localparam logic [3:0] S_MEM    = 4'd9;    // PMP check of a load or store; access if it is aligned
  localparam logic [3:0] S_MEMB   = 4'd10;   // PMP check of the second word of a misaligned one
  localparam logic [3:0] S_ACC    = 4'd11;   // access to its first word
  localparam logic [3:0] S_FIX    = 4'd12;   // ECC: correct the operands
  // a trap or interrupt writes one CSR in each cycle; the last state also reads the new pc
  localparam logic [3:0] S_TRAP1  = 4'd13;   // mepc
  localparam logic [3:0] S_TRAP2  = 4'd14;   // mcause
  localparam logic [3:0] S_TRAP3  = 4'd15;   // mtval; pc = mtvec. After MRET: only pc = mepc
  logic [3:0] state;

  // ---- debug-mode state (RISC-V external debug) ----------------------------
  logic            dbg_mode;        // 1 = halted in debug mode
  logic [XLEN-1:0] dpc;             // debug PC (0x7b1)
  logic [XLEN-1:0] dscratch0;       // 0x7b2
  logic            dcsr_ebreakm;    // dcsr.ebreakm (0x7b0[15]): EBREAK in M-mode halts
  logic            dcsr_ebreaku;    // dcsr.ebreaku (0x7b0[12]): EBREAK in U-mode halts
  logic            dcsr_step;       // dcsr.step    (0x7b0[2])
  logic [2:0]      dcsr_cause;      // dcsr.cause   (0x7b0[8:6]): 1=ebreak,3=haltreq,4=step
  logic            dbg_ar_busy;     // an Access-Register op is being serviced
  logic            step_pending;    // resumed with step=1
  logic            step_seen;       // the single stepped instruction committed
  assign dbg_halted = (state == S_HALTED);

  logic [XLEN-1:0] pc, instr;
  logic [2:0]      instr_len;   // bytes consumed by the current instruction (2 or 4)
  logic [15:0]     lo16;        // low half of a 32-bit instr that straddles a word

  // S_FETCH takes the word containing PC; S_FETCH2 the next word, for a 32-bit instruction
  // that starts at a 2-byte (odd-halfword) boundary. imem_addr is set further below.
  logic [XLEN-1:0] ea_q;     // address of the load or store after S_EXEC (SECURE: also of S_FETCH2)

  // ---- instruction word at PC, expanded if it is compressed ----------------
  // (upper half unused if it is compressed or straddles)
  wire [15:0] fetch_half = (state == S_FETCH2) ? lo16 : pc[1] ? imem_rdata[31:16] : imem_rdata[15:0];
  wire [15:0] fetch_up   = (state == S_FETCH2) ? imem_rdata[15:0] : imem_rdata[31:16];
  wire [31:0] c_instr32;                 // 0 (illegal) for a reserved compressed encoding
  wire        c_is_comp;
  mist_es_rvc u_rvc (.instr16(fetch_half), .upper16(fetch_up), .instr32(c_instr32),
                     .is_compressed(c_is_comp), .decomp_illegal());
  wire        f_z1, f_z2;                // the operand is x0
  wire [4:0]  f_rs1, f_rs2;              // register numbers of the instruction being fetched
  mist_es_rsel u_rsel (.w({fetch_up, fetch_half}), .rs1(f_rs1), .rs2(f_rs2), .zero1(f_z1), .zero2(f_z2));

  // ---- instruction field wires (const selects only in continuous assigns) --
  wire [2:0]  funct3 = instr[14:12];
  wire [4:0]  rs1    = instr[19:15];
  wire [4:0]  rs2    = instr[24:20];
  wire [4:0]  rd     = instr[11:7];
  wire [11:0] sys_imm12 = instr[31:20];

  // immediate generator (shared leaf cell)
  logic [XLEN-1:0] imm_i, imm_s, imm_b, imm_u, imm_j, id_imm;
  mist_es_immgen u_imm (.instr(instr),
    .imm_i(imm_i), .imm_s(imm_s), .imm_b(imm_b), .imm_u(imm_u), .imm_j(imm_j));

  // ---- register file -------------------------------------------------------
  logic [XLEN-1:0] rdata1, rdata2;           // operands, registered in S_FETCH / S_FETCH2
  logic            rf_we;
  logic [XLEN-1:0] wb_value;
  // debug GPR access steals the regfile ports while halted
  wire             dbg_do     = dbg_mode && dbg_ar_valid && !dbg_ar_busy;
  wire             dbg_gpr_we = dbg_do && dbg_ar_write && !dbg_ar_csr;
  wire [4:0]       rf_ra1 = (dbg_mode && dbg_ar_valid && !dbg_ar_csr) ? dbg_ar_regno[4:0] : f_rs1;
  // write port: registered, so the write happens in the cycle after the instruction finished
  logic [4:0]      rf_wa;
  logic [XLEN-1:0] rf_wd;
  logic            rf_we_eff;
  always_ff @(posedge clk) begin
    rf_wa     <= dbg_mode ? dbg_ar_regno[4:0] : rd;
    rf_wd     <= dbg_mode ? dbg_ar_wdata      : wb_value;
    rf_we_eff <= !rst && (dbg_gpr_we | rf_we);
  end
  // SECURE builds protect the GPRs with SECDED ECC (single-error-correct, double-error-detect).
  // The operand registers take the stored code words. S_EXEC works on their data bits and only
  // detects an error. If there is one, the instruction has no effect there: S_FIX corrects both
  // operands and S_EXEC is repeated.
  wire             rf_rd  = (state==S_FETCH) || (state==S_FETCH2);
  wire             rf_err;                   // an operand of S_EXEC has a correctable error
  wire  [XLEN-1:0] rf_dbg;                   // read port 1, for the debugger
  generate if (SECURE) begin : g_rf_ecc
    logic [38:0]     op1, op2;
    logic            fixed;                  // the operands have been corrected
    wire  [38:0]     raw1, raw2;
    wire  [XLEN-1:0] cor1, cor2;
    wire             err1, err2;
    mist_es_regfile_ecc #(.WRITE_FIRST(0)) u_rf (
      .clk(clk), .ra1(rf_ra1), .ra2(f_rs2), .rd1(rf_dbg), .rd2(),
      .we(rf_we_eff), .wa(rf_wa), .wd(rf_wd), .raw1(raw1), .raw2(raw2), .ecc_cerr(), .ecc_uerr()
    );
    mist_es_secded_dec u_d1 (.cw(op1), .d(cor1), .cerr(err1), .uerr());
    mist_es_secded_dec u_d2 (.cw(op2), .d(cor2), .cerr(err2), .uerr());
    always_ff @(posedge clk) begin
      if (rf_rd)               begin op1 <= f_z1 ? '0 : raw1; op2 <= f_z2 ? '0 : raw2; fixed <= 1'b0; end
      else if (state == S_FIX) begin op1[31:0] <= cor1; op2[31:0] <= cor2; fixed <= 1'b1; end
    end
    assign rdata1 = op1[31:0];
    assign rdata2 = op2[31:0];
    assign rf_err = (err1 | err2) & ~fixed;
  end else begin : g_rf
    wire [XLEN-1:0] rd1, rd2;
    mist_es_regfile #(.WRITE_FIRST(0)) u_rf (
      .clk(clk), .ra1(rf_ra1), .ra2(f_rs2), .rd1(rd1), .rd2(rd2),
      .we(rf_we_eff), .wa(rf_wa), .wd(rf_wd)
    );
    always_ff @(posedge clk) if (rf_rd) begin rdata1 <= f_z1 ? '0 : rd1; rdata2 <= f_z2 ? '0 : rd2; end
    assign rf_err = 1'b0;
    assign rf_dbg = rd1;
  end endgenerate

  // ---- decode (shared base RV32IMC decoder leaf cell) ----------------------
  alu_op_e   d_alu_op;  br_op_e  d_br_op;  md_op_e d_md_op;  wb_sel_e d_wb_sel;
  logic d_use_pc, d_use_imm, d_reg_we, d_mem_re, d_mem_we, d_mem_unsigned;
  logic [1:0] d_mem_width;
  logic d_is_branch, d_is_jal, d_is_jalr, d_is_md, d_is_csr;
  logic d_is_ecall, d_is_ebreak, d_is_mret, d_is_wfi, d_illegal, d_uses_rs2;

  mist_es_decode u_dec (
    .instr(instr), .imm_i(imm_i), .imm_s(imm_s), .imm_b(imm_b),
    .imm_u(imm_u), .imm_j(imm_j),
    .alu_op(d_alu_op), .br_op(d_br_op), .md_op(d_md_op), .wb_sel(d_wb_sel),
    .use_pc(d_use_pc), .use_imm(d_use_imm), .reg_we(d_reg_we),
    .mem_re(d_mem_re), .mem_we(d_mem_we), .mem_unsigned(d_mem_unsigned),
    .mem_width(d_mem_width), .is_branch(d_is_branch), .is_jal(d_is_jal),
    .is_jalr(d_is_jalr), .is_md(d_is_md), .is_csr(d_is_csr),
    .is_ecall(d_is_ecall), .is_ebreak(d_is_ebreak), .is_mret(d_is_mret), .is_wfi(d_is_wfi),
    .illegal(d_illegal), .uses_rs2(d_uses_rs2), .id_imm(id_imm)
  );

  // ---- datapath ------------------------------------------------------------
  wire [XLEN-1:0] alu_a = instr[2] ? pc : rdata1;              // AUIPC, JAL, JALR (LUI does not use it)
  // Second operand, from single opcode bits (enough for the instructions that use the result):
  // JAL, JALR (bits 6 and 2): 2 or 4 for the link address; LUI, AUIPC (bit 2): U immediate;
  // OP (bit 5): rs2; OP-IMM: I immediate, whose low bits are also the shift amount.
  wire [XLEN-1:0] alu_b = instr[2] ? (instr[6] ? {29'd0, instr_len} : imm_u) : instr[5] ? rdata2 : imm_i;
  logic [XLEN-1:0] alu_y;
  mist_es_alu u_alu (.op(d_alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

  // address of loads, stores and JALR: an adder of its own, the ALU would be on the way to the memory
  wire [XLEN-1:0] ea_sum = rdata1 + ((instr[6:5] == 2'b01) ? imm_s : imm_i);

  logic br_taken;
  mist_es_branch u_br (.funct3(funct3), .a(rdata1), .b(rdata2), .taken(br_taken));

  // multiply/divide; an instruction that traps does not start it
  wire ex_trap;                      // trap decided in S_EXEC
  logic md_busy, md_done; logic [XLEN-1:0] md_result;
  mist_es_muldiv u_md (
    .clk(clk), .rst(rst), .start(state==S_EXEC && d_is_md && !ex_trap && !rf_err),
    .op(d_md_op), .a(rdata1), .b(rdata2),
    .busy(md_busy), .done(md_done), .result(md_result)
  );

  // CSR
  wire  [1:0]      csr_fn = funct3[1:0];
  wire             csr_imm_mode = funct3[2];
  wire  [XLEN-1:0] csr_src = csr_imm_mode ? {27'b0, rs1} : rdata1;
  logic [XLEN-1:0] csr_rdata, csr_wval;
  always_comb unique case (csr_fn)
    2'b01:  csr_wval = csr_src;
    2'b10:  csr_wval = csr_rdata |  csr_src;
    2'b11:  csr_wval = csr_rdata & ~csr_src;
    default: csr_wval = csr_rdata;
  endcase
  wire csr_do_write = d_is_csr &&
       !((csr_fn != 2'b01) && (csr_imm_mode ? (rs1==5'd0) : (rs1==5'd0)));

  // ---- privilege + PMP (security: M/U memory isolation) --------------------
  // Only elaborated when SECURE=1 (else zero-cost: priv stays M, no PMP logic).
  localparam int NPMP = 8;
  wire [1:0]   cur_priv;
  wire         fetch_m, data_m, mmwp_w, mml_w, tw_w;
  wire [127:0] pmpcfg_w;
  wire [511:0] pmpaddr_w;

  // byte offset of the access: from the adder in S_EXEC, from ea_q later
  wire [1:0] aoff = (state==S_EXEC) ? ea_sum[1:0] : ea_q[1:0];
  // a misaligned access crosses a word boundary: word at off!=0, or half at off=3
  wire mis = (d_mem_width==2'd2 && aoff!=2'b00) || (d_mem_width==2'd1 && aoff==2'b11);
  wire [XLEN-1:2] ea_next = ea_q[XLEN-1:2] + ((SECURE && state==S_MEMB) ? 30'h3FFF_FFFF : 30'd1);

  // The PMP judges every word that is accessed, from registers: the fetch address in S_FETCH
  // (pc) and S_FETCH2 (ea_q), the load or store address in S_MEM and, for the second word of a
  // misaligned access, S_MEMB (ea_q). No word is accessed before both are allowed.
  // A fetch fault is kept until S_EXEC.
  wire             pmp_fault;
  wire             fetching = (state==S_FETCH) || (state==S_FETCH2);
  logic            if_fault;                 // the instruction in S_EXEC could not be fetched
  logic            if_second;                // it is its second word that is denied
  generate if (SECURE) begin : g_pmp
    mist_es_pmp #(.NPMP(NPMP)) u_pmp (
      .cfg(pmpcfg_w[8*NPMP-1:0]), .addrreg(pmpaddr_w[32*NPMP-1:0]),
      .addr(state==S_FETCH ? pc : ea_q), .priv_m(fetching ? fetch_m : data_m),
      .mmwp(mmwp_w), .mml(mml_w), .do_r(!fetching && d_mem_re), .do_w(!fetching && d_mem_we), .do_x(fetching),
      .fault(pmp_fault)
    );
  end else begin : g_nopmp
    assign pmp_fault = 1'b0;
  end endgenerate
  wire if_fault_now = fetching && pmp_fault;                                  // the word fetched now is denied
  wire data_fault   = SECURE && (state==S_MEM || state==S_MEMB) && pmp_fault;  // the word checked now is denied

  // EBREAK enters debug mode instead of trapping when dcsr.ebreakm (ebreaku) is set.
  wire ebreak_halts    = (cur_priv == 2'b11) ? dcsr_ebreakm : dcsr_ebreaku;
  wire ebreak_to_debug = (state==S_EXEC) && d_is_ebreak && !if_fault && ebreak_halts && !dbg_mode;

  // SECURE: in U-mode, a CSR whose privilege field (addr[9:8]) is not User, the
  // counters (mcounteren is zero), MRET, and WFI with mstatus.TW=1 are illegal.
  // Debug-mode CSR access is unaffected.
  wire priv_u      = SECURE && (cur_priv == 2'b00);
  wire priv_fault  = priv_u && ((d_is_csr && (sys_imm12[9:8] != 2'b00 || sys_imm12[11:10] == 2'b11)) ||
                                d_is_mret || (d_is_wfi && tw_w));
  // CSRs that exist; access to any other one is an illegal instruction
  function automatic logic csr_exists(input logic [11:0] a);
    casez (a)      // first match wins
      12'h300, 12'h301, 12'h304, 12'h305, 12'h310, 12'h320,        // mstatus misa mie mtvec mstatush mcountinhibit
      12'h340, 12'h341, 12'h342, 12'h343, 12'h344,                 // mscratch mepc mcause mtval mip
      12'hB00, 12'hB02, 12'hB80, 12'hB82,                          // mcycle(h) minstret(h)
      12'hC00, 12'hC02, 12'hC80, 12'hC82,                          // cycle(h) instret(h)
      12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15: csr_exists = 1'b1;   // identification
      12'b1011_?00?_????, 12'b0011_001?_????: csr_exists = (a[4:0] >= 5'd3);   // mhpmcounter(h), mhpmevent 3..31: zero
      12'h306, 12'h30A, 12'h31A, 12'h747, 12'h757,                 // mcounteren menvcfg(h) mseccfg(h)
      12'h3A0, 12'h3A1, 12'h3A2, 12'h3A3, 12'h3B?: csr_exists = SECURE;   // pmpcfg0..3 pmpaddr0..15
      default: csr_exists = 1'b0;
    endcase
  endfunction
  // Writing a read-only CSR (addr[11:10] == 11) is an illegal instruction.
  wire csr_fault   = d_is_csr && (!csr_exists(sys_imm12) || (csr_do_write && (sys_imm12[11:10] == 2'b11)));
  wire illegal_any = d_illegal | priv_fault | csr_fault;

  // Synchronous traps, before any memory access of the instruction: in S_EXEC a fetch access
  // fault, then illegal instruction / ECALL / EBREAK; in S_MEM and S_MEMB a load or store access fault.
  assign ex_trap = (state==S_EXEC) &&
                 (if_fault | illegal_any | d_is_ecall | (d_is_ebreak & ~ebreak_halts));
  wire trap = ex_trap | data_fault;
  wire [3:0] ex_cause = data_fault       ? (d_mem_re ? 4'd5 : 4'd7) :     // load, store access
                        if_fault         ? 4'd1 :                         // instr access
                        illegal_any      ? CAUSE_ILLEGAL :
                        d_is_ecall       ? (cur_priv==2'b00 ? 4'd8 : CAUSE_ECALL_M) :
                                           CAUSE_BREAKPOINT;
  // Kept for S_TRAP1..3, where pc, instr and ea_q still have their values
  logic            tr_trap;            // a trap or interrupt, not MRET
  logic            tr_irq;
  logic [3:0]      tr_cause;
  // mtval: the denied part of an access; the instruction; the address of an EBREAK
  wire [XLEN-1:0] tr_tval = (tr_irq || tr_cause[3])            ? 32'b0 :                 // interrupt, ECALL
                            (tr_cause == CAUSE_ILLEGAL)        ? instr :
                            (tr_cause == CAUSE_BREAKPOINT || (tr_cause == 4'd1 && !if_second)) ? pc :
                                                                 {ea_q[XLEN-1:2], if_second ? 2'b00 : ea_q[1:0]};
  logic [XLEN-1:0] mtvec_w, mepc_w;
  logic [XLEN-1:0] next_pc;           // PC after the instruction (set below)
  wire             irq_req;
  wire [3:0]       irq_cause;

  // commit = the cycle an instruction finishes, also when it traps. An aligned store finishes
  // where it presents its data; a misaligned access takes a second beat.
  wire ex_last = !d_mem_re && !d_is_md && !(d_mem_we && (SECURE || mis)) && !ebreak_to_debug && !rf_err;
  wire commit = (state==S_EXEC && (ex_trap || ex_last)) ||
                (SECURE && state==S_MEM && (pmp_fault || (d_mem_we && !mis))) ||
                (SECURE && state==S_MEMB && pmp_fault) ||
                (state==S_LOAD && !mis && !mem_stall) ||
                (state==S_LOAD2 && !mem_stall) ||
                (state==S_STORE2 && !mem_stall) ||
                (state==S_MD && md_done);
  // An interrupt is taken in S_FETCH, instead of the instruction at PC. All effects
  // of the previous instruction, a CSR write or MRET included, are visible there, so
  // an interrupt that it enables is taken at once. None is taken during a single step.
  wire step_done = step_pending && step_seen;
  wire take_irq  = (state==S_FETCH) && !mem_stall && irq_req && !step_pending && !dbg_haltreq;

  // debug CSR access (Access Register, abstract): dpc/dcsr/dscratch0 are local;
  // every other CSR is serviced by the shared CSR file with csr_addr stolen.
  wire        dbg_csr_local = (dbg_ar_regno==12'h7b0)||(dbg_ar_regno==12'h7b1)||(dbg_ar_regno==12'h7b2);
  wire        dbg_csr_we    = dbg_do && dbg_ar_write && dbg_ar_csr && !dbg_csr_local;
  wire [11:0] csr_addr_eff  = dbg_mode ? dbg_ar_regno : sys_imm12;
  wire        csr_we_eff    = dbg_mode ? dbg_csr_we   : (state==S_EXEC && csr_do_write && !ex_trap && !rf_err);
  wire [XLEN-1:0] csr_wdata_eff = dbg_mode ? dbg_ar_wdata : csr_wval;

  mist_es_csr #(.MISA_VAL((32'b01<<30)|(1<<8)|(1<<12)|(1<<2)),  // RV32IMC
                .U_MODE(SECURE), .TW_BIT(SECURE), .PMP_REGIONS(SECURE ? NPMP : 0)) u_csr (
    .clk(clk), .rst(rst),
    .csr_addr(csr_addr_eff), .csr_rdata(csr_rdata),
    .csr_we(csr_we_eff), .csr_wdata(csr_wdata_eff),
    .priv_o(cur_priv), .fetch_m_o(fetch_m), .data_m_o(data_m), .mmwp_o(mmwp_w), .mml_o(mml_w), .tw_o(tw_w),
    .pmpcfg_o(pmpcfg_w), .pmpaddr_o(pmpaddr_w),
    .trap_set(trap || take_irq),              // take_irq is in S_FETCH: never together
    .tw_we(tr_trap && (state==S_TRAP1 || state==S_TRAP2 || state==S_TRAP3)), .tw_sel(state[1:0]),
    .tw_data(state==S_TRAP1 ? pc : state==S_TRAP2 ? {tr_irq, 27'd0, tr_cause} : tr_tval),
    .rd_mtvec(state==S_TRAP3 && tr_trap), .rd_mepc(state==S_TRAP3 && !tr_trap),
    .irq_timer(irq_timer), .irq_soft(irq_soft), .irq_ext(irq_ext),
    .mret(state==S_EXEC && d_is_mret && !ex_trap && !rf_err), .retire(commit && !trap),
    .mtvec_o(mtvec_w), .mepc_o(mepc_w),
    .irq_req(irq_req), .irq_cause(irq_cause)
  );

  // ---- debug Access-Register read data + dcsr ------------------------------
  // dcsr: xdebugver=4, ebreakm, ebreaku, cause[8:6], step, prv (read-only)
  wire [XLEN-1:0] dcsr_val = {4'd4, 12'd0, dcsr_ebreakm, 2'd0, dcsr_ebreaku, 3'd0,
                              dcsr_cause, 3'd0, dcsr_step, cur_priv};
  assign dbg_ar_rdata = !dbg_ar_csr              ? rf_dbg     :  // GPR (ra1 = regno)
                        (dbg_ar_regno==12'h7b0)  ? dcsr_val   :
                        (dbg_ar_regno==12'h7b1)  ? dpc        :
                        (dbg_ar_regno==12'h7b2)  ? dscratch0  :
                        csr_rdata;                                // CSR (addr = regno)

  // ---- memory ports (unified shift path; misaligned = two beats) -----------
  // SECURE=0 accesses memory from S_EXEC, SECURE=1 from S_MEM (aligned) or S_ACC (misaligned).
  wire acc1 = SECURE ? ((state==S_MEM && !mis && !pmp_fault) || state==S_ACC) : (state==S_EXEC);
  wire acc2 = ((state==S_LOAD && mis) || state==S_STORE2) && !mem_stall;    // second word
  logic [31:0] ld_w0;                       // first word captured for a misaligned load

  assign dmem_addr = (state==S_LOAD || state==S_STORE2) ? {ea_next, 2'b00} :
                     SECURE ? {ea_q[XLEN-1:2], 2'b00} : {ea_sum[XLEN-1:2], 2'b00};
  assign dmem_re   = d_mem_re && (acc1 || acc2);
  assign dmem_we   = d_mem_we && (acc1 || acc2);

  wire straddle = pc[1] && (imem_rdata[17:16] == 2'b11);
  // The enable does not wait for the decision to trap (or to correct an operand): the word is not
  // used then, and S_REQ and S_FIX wait until the memory has finished.
  // After a denied first word the read of the second one may still be going on (if_fault).
  wire last_ex  = (state==S_EXEC) && !if_fault && !d_mem_re && !d_is_md && !(d_mem_we && (SECURE || mis));
  assign imem_en   = (state==S_REQ && !mem_stall) || (state==S_FETCH && !mem_stall && straddle) || last_ex ||
                     (SECURE && state==S_MEM && d_mem_we && !mis) || (commit && state!=S_EXEC && state!=S_MEM && state!=S_MEMB);
  // Store data and load data are rotated by the byte offset. The same rotation serves both words
  // of a misaligned access: the byte enables, or ld_two, pick the bytes of each.
  function automatic logic [31:0] ror8(input logic [31:0] x, input logic [1:0] n);
    case (n)
      2'd0:    ror8 = x;
      2'd1:    ror8 = {x[7:0],  x[31:8]};
      2'd2:    ror8 = {x[15:0], x[31:16]};
      default: ror8 = {x[23:0], x[31:24]};
    endcase
  endfunction
  wire [7:0]  be8    = (((d_mem_width==2'd0)?8'h01:(d_mem_width==2'd1)?8'h03:8'h0F)) << aoff;
  assign dmem_be     = !dmem_we ? 4'b0000 : (state==S_STORE2) ? be8[7:4] : be8[3:0];
  assign dmem_wdata  = ror8(rdata2, -aoff);

  wire [31:0] ld_rot = ror8(dmem_rdata, ea_q[1:0]);
  logic [31:0] lw;
  always_comb
    for (int i = 0; i < 4; i++)         // byte i comes from the first word if it lies before its end
      lw[8*i +: 8] = (state==S_LOAD2 && (i + int'(ea_q[1:0]) < 4)) ? ld_w0[8*i +: 8] : ld_rot[8*i +: 8];
  wire ld_sign = !d_mem_unsigned && ((d_mem_width==2'd0) ? lw[7] : lw[15]);
  wire [XLEN-1:0] load_data = {(d_mem_width==2'd2) ? lw[31:16] : {16{ld_sign}},
                               (d_mem_width==2'd0) ? {8{ld_sign}} : lw[15:8], lw[7:0]};

  // ---- writeback value -----------------------------------------------------
  always_comb begin
    unique case (d_wb_sel)
      WB_CSR : wb_value = csr_rdata;
      WB_MD  : wb_value = md_result;
      WB_MEM : wb_value = load_data;
      default: wb_value = alu_y;
    endcase
  end

  assign rf_we = commit && d_reg_we && !trap && (rd != 5'd0);

  // ---- next PC -------------------------------------------------------------
  wire [XLEN-1:0] jalr_t = {ea_sum[XLEN-1:1], 1'b0};
  wire [XLEN-1:0] target = pc + (instr[3] ? imm_j : imm_b);           // JAL : branch
  // pc + 0 in S_REQ, + 2 in S_FETCH (the word after pc, for a straddling instruction), else + length
  wire [2:0]      inc    = (state==S_REQ) ? 3'd0 : (state==S_FETCH) ? 3'd2 : instr_len;
  wire [XLEN-1:0] link   = pc + {29'd0, inc};
  wire            in_ex  = (state==S_EXEC);
  wire [XLEN-1:0] seq_pc = (in_ex && d_is_jalr) ? jalr_t :
                           (in_ex && (d_is_jal || (d_is_branch && br_taken))) ? target : link;
  assign imem_addr = seq_pc;
  assign next_pc = trap ? mtvec_w : d_is_mret ? mepc_w : seq_pc;      // for the trace

  // ---- FSM -----------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      state <= S_REQ;
      pc    <= RESET_PC;
      instr <= 32'h0000_0013;
      instr_len <= 3'd4;
      lo16  <= 16'h0;
      if_fault <= 1'b0; if_second <= 1'b0;
      dbg_mode <= 1'b0; dpc <= '0; dscratch0 <= '0;
      dcsr_ebreakm <= 1'b0; dcsr_ebreaku <= 1'b0; dcsr_step <= 1'b0; dcsr_cause <= 3'd0;
      dbg_ar_busy <= 1'b0; dbg_ar_done <= 1'b0;
      step_pending <= 1'b0; step_seen <= 1'b0;
    end else begin
      // ---- debug Access-Register servicing (while halted) ------------------
      dbg_ar_done <= 1'b0;
      if (dbg_do) begin
        dbg_ar_busy <= 1'b1;
        dbg_ar_done <= 1'b1;
        if (dbg_ar_write && dbg_ar_csr) unique case (dbg_ar_regno)
          12'h7b0: begin dcsr_ebreakm <= dbg_ar_wdata[15]; dcsr_ebreaku <= SECURE && dbg_ar_wdata[12]; dcsr_step <= dbg_ar_wdata[2]; end
          12'h7b1: dpc       <= {dbg_ar_wdata[XLEN-1:1], 1'b0};
          12'h7b2: dscratch0 <= dbg_ar_wdata;
          default: ;
        endcase
      end
      if (!dbg_ar_valid) dbg_ar_busy <= 1'b0;
      // record that the single stepped instruction has finished or trapped
      if (commit && !dbg_mode && step_pending) step_seen <= 1'b1;
      if (commit) if_fault <= 1'b0;

      unique case (state)
        S_REQ: if (!mem_stall) state <= S_FETCH;
        S_FETCH: if (!mem_stall) begin       // wait for the fetch to be ready
          if (dbg_haltreq && !dbg_mode) begin           // external halt request
            dpc <= pc; dcsr_cause <= 3'd3; dbg_mode <= 1'b1; state <= S_HALTED;
          end else if (step_done) begin                 // single-step complete
            dpc <= pc; dcsr_cause <= 3'd4; dbg_mode <= 1'b1; state <= S_HALTED;
            step_pending <= 1'b0; step_seen <= 1'b0;
          end else if (take_irq) begin                  // fetch the handler next
            tr_trap <= 1'b1; tr_irq <= 1'b1; tr_cause <= irq_cause; state <= S_TRAP1;
          end else if (if_fault_now) begin              // the fetched word is not used
            if_fault  <= 1'b1; if_second <= 1'b0;
            instr     <= 32'h0000_0013;
            instr_len <= 3'd4;
            state     <= S_EXEC;
          end else if (c_is_comp) begin
            instr     <= c_instr32;
            instr_len <= 3'd2;
            state     <= S_EXEC;
          end else if (!pc[1]) begin
            instr     <= c_instr32;        // aligned 32-bit
            instr_len <= 3'd4;
            state     <= S_EXEC;
          end else begin
            lo16  <= fetch_half;           // straddle: take the next word too
            if (SECURE) ea_q <= link;      // for its PMP check
            state <= S_FETCH2;
          end
        end
        S_FETCH2: if (!mem_stall) begin
          instr     <= if_fault_now ? 32'h0000_0013 : c_instr32;
          if_fault  <= if_fault_now; if_second <= 1'b1;
          instr_len <= 3'd4;
          state     <= S_EXEC;
        end
        S_EXEC: begin
          if (!if_fault) ea_q <= ea_sum;       // else it may be the denied fetch address, for mtval
          if (d_is_mret)            begin tr_trap <= 1'b0; tr_irq <= 1'b0; end
          if      (ex_trap)         begin tr_trap <= 1'b1; tr_irq <= 1'b0; tr_cause <= ex_cause; state <= S_TRAP1; end
          else if (ebreak_to_debug) begin       // EBREAK with dcsr.ebreakm
            dpc <= pc; dcsr_cause <= 3'd1; dbg_mode <= 1'b1; state <= S_HALTED;
          end
          else if (rf_err)          state <= S_FIX;
          else if (d_is_md)         state <= S_MD;
          else if (SECURE && (d_mem_re || d_mem_we)) state <= S_MEM;
          else if (d_mem_re)        state <= S_LOAD;
          else if (d_mem_we && mis) state <= S_STORE2;
          else if (d_is_mret)       state <= S_TRAP3;
          else begin pc <= seq_pc; state <= S_FETCH; end
        end
        S_TRAP1: state <= S_TRAP2;
        S_TRAP2: state <= S_TRAP3;
        S_TRAP3: begin pc <= csr_rdata; state <= S_REQ; end
        S_FIX:  if (!mem_stall) state <= S_EXEC;
        S_MEM:
          if (pmp_fault)     begin tr_trap <= 1'b1; tr_irq <= 1'b0; tr_cause <= ex_cause; if_second <= 1'b0; state <= S_TRAP1; end
          else if (mis)      begin ea_q[XLEN-1:2] <= ea_next; state <= S_MEMB; end
          else if (d_mem_re) state <= S_LOAD;
          else               begin pc <= seq_pc; state <= S_FETCH; end
        S_MEMB:
          if (pmp_fault)     begin tr_trap <= 1'b1; tr_irq <= 1'b0; tr_cause <= ex_cause; if_second <= 1'b1; state <= S_TRAP1; end
          else               begin ea_q[XLEN-1:2] <= ea_next; state <= S_ACC; end
        S_ACC:    state <= d_mem_re ? S_LOAD : S_STORE2;
        S_LOAD: if (!mem_stall) begin
          if (mis) begin ld_w0 <= ld_rot; state <= S_LOAD2; end
          else     begin pc <= seq_pc; state <= S_FETCH; end
        end
        S_LOAD2:  if (!mem_stall) begin pc <= seq_pc; state <= S_FETCH; end
        S_STORE2: if (!mem_stall) begin pc <= seq_pc; state <= S_FETCH; end
        S_MD:   if (md_done) begin pc <= seq_pc; state <= S_FETCH; end
        S_HALTED: if (dbg_resumereq) begin    // resume from debug mode
          dbg_mode <= 1'b0; pc <= dpc; state <= S_REQ;
          step_pending <= dcsr_step; step_seen <= 1'b0;
        end
        default: state <= S_REQ;
      endcase
    end
  end

  // ---- retire trace --------------------------------------------------------
  assign retire_valid  = commit;
  assign retire_pc     = pc;
  assign retire_instr  = instr;
  assign retire_rd_we  = rf_we;
  assign retire_rd     = rd;
  assign retire_rd_val = wb_value;

  // ---- RISC-V Formal Interface --------------------------------------------
`ifdef RISCV_FORMAL
  logic [63:0] rvfi_order_r;
  logic        rvfi_intr_r;     // next retire is the first instr of a handler
  always_ff @(posedge clk) begin
    if (rst) begin
      rvfi_order_r <= 64'd0;
      rvfi_intr_r  <= 1'b0;
    end else if (commit) begin
      rvfi_order_r <= rvfi_order_r + 64'd1;
      rvfi_intr_r  <= trap;            // we just vectored to mtvec
    end else if (take_irq) rvfi_intr_r <= 1'b1;
  end

  assign rvfi_valid     = commit;
  assign rvfi_order     = rvfi_order_r;
  assign rvfi_insn      = instr;
  assign rvfi_trap      = trap;
  assign rvfi_halt      = 1'b0;
  assign rvfi_intr      = rvfi_intr_r;
  assign rvfi_mode      = cur_priv;
  assign rvfi_ixl       = 2'b01;            // XLEN = 32
  assign rvfi_rs1_addr  = rs1;
  assign rvfi_rs2_addr  = d_uses_rs2 ? rs2 : 5'd0;
  assign rvfi_rs1_rdata = rdata1;
  assign rvfi_rs2_rdata = d_uses_rs2 ? rdata2 : 32'd0;
  assign rvfi_rd_addr   = rf_we ? rd : 5'd0;
  assign rvfi_rd_wdata  = rf_we ? wb_value : 32'd0;   // x0 => wdata must be 0
  assign rvfi_pc_rdata  = pc;
  assign rvfi_pc_wdata  = next_pc;
  // memory channel (effective word-aligned access; byte masks from width/offset)
  assign rvfi_mem_addr  = (state==S_EXEC) ? {ea_sum[XLEN-1:2], 2'b00} : {ea_q[XLEN-1:2], 2'b00};
  assign rvfi_mem_rmask = (d_mem_re && !trap) ? be8[3:0] : 4'd0;
  assign rvfi_mem_wmask = (d_mem_we && !trap) ? dmem_be  : 4'd0;
  assign rvfi_mem_rdata = dmem_rdata;
  assign rvfi_mem_wdata = dmem_wdata;
`endif
endmodule
