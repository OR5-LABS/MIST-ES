// tb_rsel.sv - mist_es_rsel against mist_es_rvc for all 65536 halfwords: the early register
// numbers must be those of the expanded instruction wherever it reads rs1 or rs2.
`timescale 1ns/1ps
module tb_rsel;
  logic [16:0] h; wire [31:0] x; wire comp, bad; wire [4:0] n1r, n2r; wire z1, z2; wire [4:0] r1 = z1 ? 5'd0 : n1r, r2 = z2 ? 5'd0 : n2r; int errors = 0, n1 = 0, n2 = 0;
  mist_es_rvc  u_x (.instr16(h[15:0]), .upper16(16'hA5C3), .instr32(x), .is_compressed(comp), .decomp_illegal(bad));
  mist_es_rsel u_r (.w({16'hA5C3, h[15:0]}), .rs1(n1r), .rs2(n2r), .zero1(z1), .zero2(z2));
  wire uses1 = x[6:0] == 7'h03 || x[6:0] == 7'h13 || x[6:0] == 7'h23 || x[6:0] == 7'h33 || x[6:0] == 7'h63 || x[6:0] == 7'h67;
  wire uses2 = x[6:0] == 7'h23 || x[6:0] == 7'h33 || x[6:0] == 7'h63;
  initial begin
    for (h = 0; h < 17'h10000; h = h + 1) begin
      #1;
      if (comp && !bad && uses1) begin n1++; if (r1 != x[19:15]) errors++; end
      if (comp && !bad && uses2) begin n2++; if (r2 != x[24:20]) errors++; end
    end
    if (errors == 0 && n1 > 20000 && n2 > 10000) $display("RSEL: PASS (%0d rs1, %0d rs2 compared)", n1, n2);
    else $display("RSEL: FAIL (%0d errors, %0d rs1, %0d rs2)", errors, n1, n2);
    $finish;
  end
endmodule
