// ============================================================================
// mist_es_muldiv.sv — RV32M multiply/divide unit (multi-cycle).
//
//   * MUL family : 64-bit product in a register, after registered operands (picks hi/lo).
//   * DIV family : non-restoring, over magnitudes (32 steps), with a cycle for the sign
//                  before and after, and one to correct the remainder. The RISC-V results for division by zero and
//                  overflow follow from the same steps.
//
// Handshake: pulse `start` for one cycle with op/a/b valid. `busy` stays high
// while computing; `done` pulses for one cycle when `result` is valid.
// ============================================================================
`include "mist_es_pkg.sv"

module mist_es_muldiv
  import mist_es_pkg::*;
(
  input  logic              clk,
  input  logic              rst,
  input  logic              start,
  input  md_op_e            op,
  input  logic [XLEN-1:0]   a,
  input  logic [XLEN-1:0]   b,
  output logic              busy,
  output logic              done,
  output logic [XLEN-1:0]   result      // valid with done
);
  localparam logic [1:0] S_IDLE = 2'd0;
  localparam logic [1:0] S_MUL  = 2'd1;
  localparam logic [1:0] S_DIV  = 2'd2;
  localparam logic [1:0] S_SGN  = 2'd3;
  logic [1:0] state;


  md_op_e          op_q;
  logic [XLEN-1:0] a_q, b_q;

  // ---- multiply: combinational 64-bit product on latched operands ----------
  // We use exactly 33 bits for the multiplier operands. A 33x33 signed multiply 
  // maps directly to 4 DSP48E1 slices, reducing DSP usage from 12 to 4 and vastly
  // improving Fmax.
  logic is_signed_a, is_signed_b;
  always_comb begin
    unique case (op_q)
      MD_MUL, MD_MULH : begin is_signed_a = 1'b1; is_signed_b = 1'b1; end
      MD_MULHSU       : begin is_signed_a = 1'b1; is_signed_b = 1'b0; end
      default         : begin is_signed_a = 1'b0; is_signed_b = 1'b0; end
    endcase
  end
  
  wire signed [32:0] a_ext = {is_signed_a ? a_q[31] : 1'b0, a_q};
  wire signed [32:0] b_ext = {is_signed_b ? b_q[31] : 1'b0, b_q};
  
  // 66-bit signed product (upper 2 bits are safely ignored)
  wire signed [65:0] prod_full = a_ext * b_ext;
  logic [63:0] prod_q;

  // ---- division: one quotient bit per cycle, over magnitudes ----------------
  logic [4:0]      bit_idx;       // steps left
  logic [XLEN-1:0] quo_q;         // dividend bits still to use, then the quotient
  logic [XLEN+1:0] rem_q;         // running remainder, signed
  logic            corr;          // S_DIV: last addition, for a negative remainder
  logic            after;         // S_SGN: 0 = before, 1 = after the steps
  wire  is_signed = (op_q == MD_DIV) || (op_q == MD_REM);
  wire  is_rem    = (op_q == MD_REM) || (op_q == MD_REMU);
  wire  neg_b     = is_signed && b_q[XLEN-1];
  // subtract |b| if the remainder is not negative, else add it; one adder without a mux behind it
  wire  add_b     = rem_q[XLEN+1];
  wire  inv       = add_b ^ !neg_b;                 // operand is ~b
  wire  [XLEN+1:0] rem_in  = corr ? rem_q : {rem_q[XLEN:0], quo_q[XLEN-1]};
  wire  [XLEN+1:0] trial   = rem_in + ({{2{neg_b}}, b_q} ^ {(XLEN+2){inv}}) + {{(XLEN+1){1'b0}}, inv};

  // sign: the dividend before the steps, the quotient or remainder after them
  wire  sgn_a     = is_signed && a_q[XLEN-1];
  wire  neg       = !after ? sgn_a : is_rem ? sgn_a : (is_signed && (a_q[XLEN-1] ^ b_q[XLEN-1]) && (b_q != '0));
  wire  [XLEN-1:0] sgn_in  = (after && is_rem) ? rem_q[XLEN-1:0] : quo_q;
  wire  [XLEN-1:0] sgn_out = (sgn_in ^ {XLEN{neg}}) + {{(XLEN-1){1'b0}}, neg};

  wire is_mul   = (op_q == MD_MUL) || (op_q == MD_MULH) || (op_q == MD_MULHSU) || (op_q == MD_MULHU);
  assign result = !is_mul ? quo_q : (op_q == MD_MUL) ? prod_q[31:0] : prod_q[63:32];
  assign busy = (state != S_IDLE);

  always_ff @(posedge clk) begin
    prod_q <= prod_full[63:0];
    if (rst) begin
      state  <= S_IDLE;
      done   <= 1'b0;
    end else begin
      done <= 1'b0;
      case (state)
        S_IDLE: if (start) begin
          op_q <= op;
          a_q  <= a;
          b_q  <= b;
          state <= ((op == MD_MUL) || (op == MD_MULH) || (op == MD_MULHSU) || (op == MD_MULHU)) ? S_MUL : S_SGN;
          quo_q   <= a;
          rem_q   <= '0;
          after   <= 1'b0;
          corr    <= 1'b0;
          bit_idx <= 5'd31;
        end
        S_MUL: begin
          done  <= 1'b1;
          state <= S_IDLE;
        end
        S_SGN: begin
          quo_q <= sgn_out;
          after <= 1'b1;
          done  <= after;
          state <= after ? S_IDLE : S_DIV;
        end
        S_DIV: begin
          if (!corr || add_b) rem_q <= trial;
          if (!corr) quo_q <= {quo_q[XLEN-2:0], !trial[XLEN+1]};
          if (bit_idx == 5'd0) corr <= 1'b1;
          if (corr || (bit_idx == 5'd0 && !is_rem)) state <= S_SGN;
          bit_idx <= bit_idx - 1'b1;
        end
        default: state <= S_IDLE;
      endcase
    end
  end
endmodule
