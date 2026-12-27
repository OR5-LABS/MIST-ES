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
  output logic [XLEN-1:0]   imem_addr,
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
  // memory wait-state: 1 = current fetch/load/store not ready (bus latency).
  // Tie 0 for zero-latency memory (behaviour unchanged).
  input  logic              mem_stall,
  output logic              mem_req,     // 1 = a fetch/load/store is in progress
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

  // S_FETCH reads the word containing PC; S_FETCH2 reads the next word for a
  // 32-bit instruction that starts at a 2-byte (odd-halfword) boundary.
  assign imem_addr = (state == S_FETCH2) ? ({pc[XLEN-1:2], 2'b00} + 32'd4) : pc;

  // ---- RVC: decompress the 16-bit halfword at PC ---------------------------
  wire [15:0] fetch_half = pc[1] ? imem_rdata[31:16] : imem_rdata[15:0];
  wire [31:0] c_instr32;
  wire        c_is_comp, c_illegal;
  mist_es_rvc u_rvc (.instr16(fetch_half), .instr32(c_instr32),
                     .is_compressed(c_is_comp), .decomp_illegal(c_illegal));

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
  logic [XLEN-1:0] rdata1, rdata2;
  logic            rf_we;
  logic [XLEN-1:0] wb_value;
  // debug GPR access steals the regfile ports while halted
  wire             dbg_do     = dbg_mode && dbg_ar_valid && !dbg_ar_busy;
  wire             dbg_gpr_we = dbg_do && dbg_ar_write && !dbg_ar_csr;
  wire [4:0]       rf_ra1 = (dbg_mode && dbg_ar_valid && !dbg_ar_csr) ? dbg_ar_regno[4:0] : rs1;
  wire [4:0]       rf_wa  = dbg_gpr_we ? dbg_ar_regno[4:0] : rd;
  wire [XLEN-1:0]  rf_wd  = dbg_gpr_we ? dbg_ar_wdata     : wb_value;
  wire             rf_we_eff = dbg_gpr_we | rf_we;
  // SECURE builds protect the GPRs with SECDED ECC (single-error-correct,
  // double-error-detect) for register-file hardening.
  wire ecc_cerr, ecc_uerr;
  generate if (SECURE) begin : g_rf_ecc
    mist_es_regfile_ecc #(.WRITE_FIRST(0)) u_rf (
      .clk(clk), .ra1(rf_ra1), .ra2(rs2), .rd1(rdata1), .rd2(rdata2),
      .we(rf_we_eff), .wa(rf_wa), .wd(rf_wd),
      .ecc_cerr(ecc_cerr), .ecc_uerr(ecc_uerr)
    );
  end else begin : g_rf
    mist_es_regfile #(.WRITE_FIRST(0)) u_rf (
      .clk(clk), .ra1(rf_ra1), .ra2(rs2), .rd1(rdata1), .rd2(rdata2),
      .we(rf_we_eff), .wa(rf_wa), .wd(rf_wd)
    );
    assign ecc_cerr = 1'b0;
    assign ecc_uerr = 1'b0;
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
  wire [XLEN-1:0] alu_a = d_use_pc  ? pc     : rdata1;
  wire [XLEN-1:0] alu_b = d_use_imm ? id_imm : rdata2;
  logic [XLEN-1:0] alu_y;
  mist_es_alu u_alu (.op(d_alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

  logic br_taken;
  mist_es_branch u_br (.br_op(d_br_op), .a(rdata1), .b(rdata2), .taken(br_taken));

  // multiply/divide; an instruction that traps does not start it
  wire ex_trap;
  logic md_busy, md_done; logic [XLEN-1:0] md_result;
  mist_es_muldiv u_md (
    .clk(clk), .rst(rst), .start(state==S_EXEC && d_is_md && !ex_trap),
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

  wire [1:0] aoff = alu_y[1:0];
  // a misaligned access crosses a word boundary: word at off!=0, or half at off=3
  wire mis = (d_mem_width==2'd2 && aoff!=2'b00) || (d_mem_width==2'd1 && aoff==2'b11);
  wire [XLEN-1:0] data_word2 = {alu_y[XLEN-1:2], 2'b00} + 32'd4;   // its second word

  // The PMP judges every word that is accessed. Checker A sees the fetch address in
  // S_FETCH / S_FETCH2 and the second word of a misaligned load or store in S_EXEC;
  // checker B sees the load/store address. A fetch fault is kept until S_EXEC.
  wire             if_fault_now;             // the word being fetched is denied
  logic            if_fault;                 // the instruction in S_EXEC could not be fetched
  logic [XLEN-1:0] if_tval;                  // address of the denied part
  wire             data_fault1, data_fault2;
  generate if (SECURE) begin : g_pmp
    wire fa;
    wire in_exec = (state==S_EXEC);
    mist_es_pmp #(.NPMP(NPMP)) u_pmp_a (
      .cfg(pmpcfg_w[8*NPMP-1:0]), .addrreg(pmpaddr_w[32*NPMP-1:0]),
      .addr(in_exec ? data_word2 : imem_addr), .priv_m(in_exec ? data_m : fetch_m),
      .mmwp(mmwp_w), .mml(mml_w), .do_r(in_exec && d_mem_re), .do_w(in_exec && d_mem_we), .do_x(!in_exec),
      .fault(fa)
    );
    mist_es_pmp #(.NPMP(NPMP)) u_pmp_b (
      .cfg(pmpcfg_w[8*NPMP-1:0]), .addrreg(pmpaddr_w[32*NPMP-1:0]),
      .addr(alu_y), .priv_m(data_m), .mmwp(mmwp_w), .mml(mml_w), .do_r(d_mem_re), .do_w(d_mem_we), .do_x(1'b0),
      .fault(data_fault1)
    );
    assign if_fault_now = !in_exec && fa;
    assign data_fault2  = in_exec && mis && fa;
  end else begin : g_nopmp
    assign if_fault_now = 1'b0;
    assign data_fault1  = 1'b0;
    assign data_fault2  = 1'b0;
  end endgenerate
  wire data_fault = (d_mem_re | d_mem_we) && (data_fault1 | data_fault2);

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

  // Synchronous trap, taken in S_EXEC before any memory access. Priority: fetch
  // access fault, illegal instruction / ECALL / EBREAK, load or store access fault.
  assign ex_trap = (state==S_EXEC) &&
                 (if_fault | illegal_any | d_is_ecall | (d_is_ebreak & ~ebreak_halts) | data_fault);
  wire [3:0] ex_cause = if_fault         ? 4'd1 :                         // instr access
                        illegal_any      ? CAUSE_ILLEGAL :
                        d_is_ecall       ? (cur_priv==2'b00 ? 4'd8 : CAUSE_ECALL_M) :
                        d_is_ebreak      ? CAUSE_BREAKPOINT :
                        d_mem_re         ? 4'd5 : 4'd7;                   // load, store access
  wire [XLEN-1:0] ex_tval = if_fault     ? if_tval :
                            illegal_any  ? instr :
                            d_is_ecall   ? 32'b0 :
                            d_is_ebreak  ? pc :                           // breakpoint: address of the EBREAK
                            data_fault1  ? alu_y : data_word2;            // the denied part of the access
  logic [XLEN-1:0] mtvec_w, mepc_w;
  logic [XLEN-1:0] next_pc;           // PC after the instruction (set below)
  wire             irq_req;
  wire [3:0]       irq_cause;

  // commit = the cycle an instruction finishes, also when it traps (misaligned
  // memory accesses take a 2nd beat). Memory commits are gated on !mem_stall so a
  // not-ready bus never double-commits.
  wire commit = (state==S_EXEC && (ex_trap || (!d_mem_re && !d_is_md && !(d_mem_we && mis)
                                && !(d_mem_we && mem_stall) && !ebreak_to_debug))) ||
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
  wire        csr_we_eff    = dbg_mode ? dbg_csr_we   : (commit && csr_do_write && !ex_trap);
  wire [XLEN-1:0] csr_wdata_eff = dbg_mode ? dbg_ar_wdata : csr_wval;

  mist_es_csr #(.MISA_VAL((32'b01<<30)|(1<<8)|(1<<12)|(1<<2)),  // RV32IMC
                .U_MODE(SECURE), .TW_BIT(SECURE), .PMP_REGIONS(SECURE ? NPMP : 0)) u_csr (
    .clk(clk), .rst(rst),
    .csr_addr(csr_addr_eff), .csr_rdata(csr_rdata),
    .csr_we(csr_we_eff), .csr_wdata(csr_wdata_eff),
    .priv_o(cur_priv), .fetch_m_o(fetch_m), .data_m_o(data_m), .mmwp_o(mmwp_w), .mml_o(mml_w), .tw_o(tw_w),
    .pmpcfg_o(pmpcfg_w), .pmpaddr_o(pmpaddr_w),
    .trap_set(ex_trap || take_irq),           // S_EXEC, S_FETCH: never together
    .trap_cause({1'b0, take_irq ? irq_cause : ex_cause}),
    .trap_interrupt(take_irq),
    .trap_epc(pc),
    .trap_tval(take_irq ? 32'b0 : ex_tval),
    .irq_timer(irq_timer), .irq_soft(irq_soft), .irq_ext(irq_ext),
    .mret(commit && d_is_mret && !ex_trap), .retire(commit && !ex_trap),
    .mtvec_o(mtvec_w), .mepc_o(mepc_w),
    .irq_req(irq_req), .irq_cause(irq_cause)
  );

  // ---- debug Access-Register read data + dcsr ------------------------------
  // dcsr: xdebugver=4, ebreakm, ebreaku, cause[8:6], step, prv (read-only)
  wire [XLEN-1:0] dcsr_val = {4'd4, 12'd0, dcsr_ebreakm, 2'd0, dcsr_ebreaku, 3'd0,
                              dcsr_cause, 3'd0, dcsr_step, cur_priv};
  assign dbg_ar_rdata = !dbg_ar_csr              ? rdata1     :  // GPR (ra1 = regno)
                        (dbg_ar_regno==12'h7b0)  ? dcsr_val   :
                        (dbg_ar_regno==12'h7b1)  ? dpc        :
                        (dbg_ar_regno==12'h7b2)  ? dscratch0  :
                        csr_rdata;                                // CSR (addr = regno)

  // ---- memory ports (unified shift path; misaligned = two beats) -----------
  wire is_load_ex  = (state==S_EXEC) && d_mem_re && !ex_trap;
  wire is_store_ex = (state==S_EXEC) && d_mem_we && !ex_trap;
  logic [31:0] ld_w0;                       // first word captured for a misaligned load

  assign dmem_addr = (state==S_LOAD2 || state==S_STORE2)
                       ? data_word2 : {alu_y[XLEN-1:2],2'b00};
  assign dmem_re   = (state==S_LOAD) || (state==S_LOAD2);
  assign dmem_we   = is_store_ex || (state==S_STORE2);
  // a memory transaction is in progress (for an external bus to act on)
  assign mem_req   = (state==S_FETCH) || (state==S_FETCH2) ||
                     (state==S_LOAD)  || (state==S_LOAD2)  ||
                     (state==S_STORE2) || is_store_ex;

  // store value placed at the byte offset within an 8-byte window
  wire [31:0] st_val = (d_mem_width==2'd0) ? {24'b0, rdata2[7:0]} :
                       (d_mem_width==2'd1) ? {16'b0, rdata2[15:0]} : rdata2;
  wire [63:0] st_sh  = {32'b0, st_val} << {aoff, 3'b000};      // << aoff*8
  wire [7:0]  be8    = (((d_mem_width==2'd0)?8'h01:(d_mem_width==2'd1)?8'h03:8'h0F)) << aoff;
  assign dmem_be     = (state==S_STORE2) ? be8[7:4] : (is_store_ex ? be8[3:0] : 4'b0000);
  assign dmem_wdata  = (state==S_STORE2) ? st_sh[63:32] : st_sh[31:0];

  // load assembly: {word1,word0} >> aoff*8, then width-extract
  wire [63:0] ld_comb = (state==S_LOAD2) ? {dmem_rdata, ld_w0} : {32'b0, dmem_rdata};
  wire [63:0] ld_sh   = ld_comb >> {aoff, 3'b000};
  wire [7:0]  lb = ld_sh[7:0]; wire [15:0] lh = ld_sh[15:0]; wire [31:0] lw = ld_sh[31:0];
  wire [XLEN-1:0] load_data =
      (d_mem_width==2'd0) ? (d_mem_unsigned ? {24'b0,lb} : {{24{lb[7]}},lb}) :
      (d_mem_width==2'd1) ? (d_mem_unsigned ? {16'b0,lh} : {{16{lh[15]}},lh}) : lw;

  // ---- writeback value -----------------------------------------------------
  always_comb begin
    if (state==S_LOAD || state==S_LOAD2) wb_value = load_data;
    else if (state==S_MD)   wb_value = md_result;
    else unique case (d_wb_sel)
      WB_PC4 : wb_value = pc + {29'd0, instr_len};   // link = PC + (2 or 4)
      WB_CSR : wb_value = csr_rdata;
      WB_MD  : wb_value = md_result;
      default: wb_value = alu_y;
    endcase
  end

  assign rf_we = commit && d_reg_we && !ex_trap && (rd != 5'd0);

  // ---- next PC -------------------------------------------------------------
  wire [XLEN-1:0] jalr_t = (rdata1 + id_imm) & ~32'd1;
  always_comb begin
    if      (ex_trap)                 next_pc = mtvec_w;
    else if (d_is_mret)               next_pc = mepc_w;
    else if (d_is_jal)                next_pc = pc + id_imm;
    else if (d_is_jalr)               next_pc = jalr_t;
    else if (d_is_branch && br_taken) next_pc = pc + id_imm;
    else                              next_pc = pc + {29'd0, instr_len};
  end

  // ---- FSM -----------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      state <= S_FETCH;
      pc    <= RESET_PC;
      instr <= 32'h0000_0013;
      instr_len <= 3'd4;
      lo16  <= 16'h0;
      if_fault <= 1'b0; if_tval <= '0;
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
        S_FETCH: if (!mem_stall) begin       // wait for the fetch to be ready
          if (dbg_haltreq && !dbg_mode) begin           // external halt request
            dpc <= pc; dcsr_cause <= 3'd3; dbg_mode <= 1'b1; state <= S_HALTED;
          end else if (step_done) begin                 // single-step complete
            dpc <= pc; dcsr_cause <= 3'd4; dbg_mode <= 1'b1; state <= S_HALTED;
            step_pending <= 1'b0; step_seen <= 1'b0;
          end else if (take_irq) begin                  // fetch the handler next
            pc <= mtvec_w;
          end else if (if_fault_now) begin              // the fetched word is not used
            if_fault  <= 1'b1; if_tval <= pc;
            instr     <= 32'h0000_0013;
            instr_len <= 3'd4;
            state     <= S_EXEC;
          end else if (c_is_comp) begin
            instr     <= c_illegal ? 32'h0000_0000 : c_instr32;  // 0 => illegal
            instr_len <= 3'd2;
            state     <= S_EXEC;
          end else if (!pc[1]) begin
            instr     <= imem_rdata;       // aligned 32-bit
            instr_len <= 3'd4;
            state     <= S_EXEC;
          end else begin
            lo16  <= imem_rdata[31:16];    // straddle: grab next word
            state <= S_FETCH2;
          end
        end
        S_FETCH2: if (!mem_stall) begin
          instr     <= if_fault_now ? 32'h0000_0013 : {imem_rdata[15:0], lo16};
          if_fault  <= if_fault_now; if_tval <= imem_addr;
          instr_len <= 3'd4;
          state     <= S_EXEC;
        end
        S_EXEC: begin
          if      (ebreak_to_debug) begin       // EBREAK with dcsr.ebreakm
            dpc <= pc; dcsr_cause <= 3'd1; dbg_mode <= 1'b1; state <= S_HALTED;
          end
          else if (d_mem_re && !ex_trap)        state <= S_LOAD;
          else if (d_is_md  && !ex_trap)        state <= S_MD;
          else if (d_mem_we && !ex_trap && mis) begin
            if (!mem_stall) state <= S_STORE2;   // hold beat0 until accepted
          end
          else if (d_mem_we && !ex_trap) begin
            if (!mem_stall) begin pc <= next_pc; state <= S_FETCH; end  // aligned store
          end
          else begin pc <= next_pc; state <= S_FETCH; end                // ALU/branch
        end
        S_LOAD: if (!mem_stall) begin
          if (mis) begin ld_w0 <= dmem_rdata; state <= S_LOAD2; end
          else     begin pc <= next_pc; state <= S_FETCH; end
        end
        S_LOAD2:  if (!mem_stall) begin pc <= next_pc; state <= S_FETCH; end
        S_STORE2: if (!mem_stall) begin pc <= next_pc; state <= S_FETCH; end
        S_MD:   if (md_done) begin pc <= next_pc; state <= S_FETCH; end
        S_HALTED: if (dbg_resumereq) begin    // resume from debug mode
          dbg_mode <= 1'b0; pc <= dpc; state <= S_FETCH;
          step_pending <= dcsr_step; step_seen <= 1'b0;
        end
        default: state <= S_FETCH;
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
      rvfi_intr_r  <= ex_trap;            // we just vectored to mtvec
    end else if (take_irq) rvfi_intr_r <= 1'b1;
  end

  assign rvfi_valid     = commit;
  assign rvfi_order     = rvfi_order_r;
  assign rvfi_insn      = instr;
  assign rvfi_trap      = ex_trap;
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
  assign rvfi_mem_addr  = {alu_y[XLEN-1:2], 2'b00};
  assign rvfi_mem_rmask = (d_mem_re && !ex_trap) ? be8[3:0] : 4'd0;
  assign rvfi_mem_wmask = (d_mem_we && !ex_trap) ? dmem_be  : 4'd0;
  assign rvfi_mem_rdata = dmem_rdata;
  assign rvfi_mem_wdata = dmem_wdata;
`endif
endmodule
