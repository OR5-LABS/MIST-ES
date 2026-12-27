// tb_regfile_ecc.sv — unit test for mist_es_regfile_ecc (SECDED).
//   * write a known value, inject a SINGLE-bit storage flip -> read is CORRECTED
//     and ecc_cerr pulses.
//   * inject a DOUBLE-bit flip -> ecc_uerr (uncorrectable) is detected.
`timescale 1ns/1ps
module tb_regfile_ecc;
  logic clk = 0; always #5 clk = ~clk;
  logic [4:0] ra1, ra2, wa;
  logic [31:0] rd1, rd2, wd;
  logic we, cerr, uerr;

  mist_es_regfile_ecc #(.WRITE_FIRST(0)) dut (
    .clk(clk), .ra1(ra1), .ra2(ra2), .rd1(rd1), .rd2(rd2),
    .we(we), .wa(wa), .wd(wd), .ecc_cerr(cerr), .ecc_uerr(uerr));

  integer errors = 0;
  reg [38:0] tmp;
  task chk(input [255:0] n, input v, input e);
    begin if (v!==e) begin $display("FAIL %0s got=%b exp=%b",n,v,e); errors++; end
          else $display("ok   %0s = %b", n, v); end
  endtask

  initial begin
    ra1=0; ra2=0; wa=0; wd=0; we=0;
    @(posedge clk);
    // write x5 = 0xDEADBEEF
    wa=5; wd=32'hDEAD_BEEF; we=1; @(posedge clk); we=0;
    ra1=5; #1;
    chk("clean read", rd1===32'hDEAD_BEEF, 1'b1);
    chk("clean cerr", cerr, 1'b0);

    // inject ONE stored bit flip in x5's data field -> must be corrected
    tmp = dut.regs[5]; tmp[3] = ~tmp[3]; dut.regs[5] = tmp; #1;
    chk("SEC corrected data",    rd1===32'hDEAD_BEEF, 1'b1);
    chk("SEC cerr pulse",        cerr, 1'b1);
    chk("SEC not uncorrectable", uerr, 1'b0);

    // inject a SECOND flip (now 2 bits corrupt) -> uncorrectable, DETECTED
    tmp = dut.regs[5]; tmp[10] = ~tmp[10]; dut.regs[5] = tmp; #1;
    chk("DED detected", uerr, 1'b1);

    // repair both, back to clean
    tmp = dut.regs[5]; tmp[3] = ~tmp[3]; tmp[10] = ~tmp[10]; dut.regs[5] = tmp; #1;
    chk("post clean read", rd1===32'hDEAD_BEEF, 1'b1);
    chk("post clean uerr", uerr, 1'b0);

    // every single-bit and every double-bit error of a stored word, for several data values
    for (int w = 0; w < 8; w++) begin
      logic [31:0] v; logic [38:0] good; int bad;
      v = (w == 0) ? 32'h0 : (w == 1) ? 32'hFFFF_FFFF : $urandom; bad = 0;
      wd = v; we = 1; @(posedge clk); #1; we = 0; good = dut.regs[5];
      for (int i = 0; i < 39; i++) begin
        dut.regs[5] = good ^ (39'd1 << i); #1;
        if (rd1 !== v || !cerr || uerr) bad++;
        for (int j = i + 1; j < 39; j++) begin
          dut.regs[5] = good ^ (39'd1 << i) ^ (39'd1 << j); #1;
          if (!uerr || cerr) bad++;
        end
      end
      dut.regs[5] = good; #1;
      chk("all 39 single and 741 double errors", bad == 0, 1'b1);
    end

    if (errors==0) $display("ECC: PASS"); else $display("ECC: FAIL (%0d)", errors);
    $finish;
  end
endmodule
