// ============================================================================
// mist_es_branch.sv — conditional-branch comparator (shared leaf cell).
// Given a decoded branch op and the two (already-forwarded) operands, decides
// whether the branch is taken. Purely combinational.
// ============================================================================
`include "mist_es_pkg.sv"

module mist_es_branch
  import mist_es_pkg::*;
(
  input  logic [2:0]      funct3,    // of a branch: {less-than, unsigned, inverted}
  input  logic [XLEN-1:0] a,
  input  logic [XLEN-1:0] b,
  output logic            taken
);
  // a < b with two bits for each carry bit: a pair generates a carry if it is less, passes it if equal
  logic [15:0] less, less_eq;
  always_comb
    for (int i = 0; i < 16; i++) begin
      less[i]    = (a[2*i +: 2] <  b[2*i +: 2]);
      less_eq[i] = (a[2*i +: 2] <= b[2*i +: 2]);
    end
  wire [16:0] chain = {1'b0, less} + {1'b0, less_eq};
  wire ltu = chain[16];
  wire lt  = (a[XLEN-1] != b[XLEN-1]) ? (a[XLEN-1] ^ funct3[1]) : ltu;
  assign taken = (funct3[2] ? lt : (a == b)) ^ funct3[0];
endmodule
