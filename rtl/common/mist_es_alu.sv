// ============================================================================
// mist_es_alu.sv — Combinational RV32I ALU.
// ============================================================================
`include "mist_es_pkg.sv"

module mist_es_alu
  import mist_es_pkg::*;
(
  input  alu_op_e          op,
  input  logic [XLEN-1:0]  a,
  input  logic [XLEN-1:0]  b,
  output logic [XLEN-1:0]  y
);
  // one adder for add, subtract and both comparisons; one right shifter, SLL reverses its bits
  wire              sub = (op != ALU_ADD);
  wire [XLEN:0]     sum = {1'b0, a} + {1'b0, b ^ {XLEN{sub}}} + {{XLEN{1'b0}}, sub};
  wire              ltu = !sum[XLEN];
  wire              lt  = (a[XLEN-1] != b[XLEN-1]) ? a[XLEN-1] : ltu;
  logic [XLEN-1:0]  sh_in, sh, sh_rev;
  always_comb begin
    for (int i = 0; i < XLEN; i++) sh_in[i] = (op == ALU_SLL) ? a[XLEN-1-i] : a[i];
    sh = $unsigned($signed({(op == ALU_SRA) & a[XLEN-1], sh_in}) >>> b[4:0]);
    for (int i = 0; i < XLEN; i++) sh_rev[i] = sh[XLEN-1-i];
  end

  always_comb begin
    unique case (op)
      ALU_ADD, ALU_SUB: y = sum[XLEN-1:0];
      ALU_SLT:    y = {31'd0, lt};
      ALU_SLTU:   y = {31'd0, ltu};
      ALU_SLL:    y = sh_rev;
      ALU_SRL, ALU_SRA: y = sh;
      ALU_XOR:    y = a ^ b;
      ALU_OR:     y = a | b;
      ALU_AND:    y = a & b;
      ALU_PASS_B: y = b;
      default:    y = '0;
    endcase
  end
endmodule
