`timescale 1ns/1ps
module tb;
  reg clk = 0; always #10 clk = ~clk;            // 50 MHz
  reg sck = 0, ss_n = 1, mosi = 0; wire miso, oe;
  ringrng dut (.clk(clk), .clk_en(), .spi_sck(sck), .spi_ss_n(ss_n),
               .spi_mosi(mosi), .spi_miso(miso), .spi_miso_oe(oe));
  integer errors = 0;

  task xfer(input [7:0] t, output [7:0] r);
    integer i;
    begin
      r = 0;
      for (i = 7; i >= 0; i = i - 1) begin
        mosi = t[i]; #100; sck = 1; r = {r[6:0], miso}; #100; sck = 0;
      end
    end
  endtask

  reg [7:0] r, b [0:63];
  integer k, nz;
  initial begin
    #2000;                                  // power-on reset
    // PING
    ss_n = 0; #200; xfer(8'hA0, r); xfer(8'h00, r); #200; ss_n = 1;
    if (r !== 8'hC3) begin $display("FAIL ping %h", r); errors = errors + 1; end
    #500;
    ss_n = 0; #200; xfer(8'hA6, r); xfer(8'h00, r); #200; ss_n = 1;
    if (r !== 8'h21) begin $display("FAIL id %h", r); errors = errors + 1; end
    // wait for FIFO to fill (von Neumann: slow), then check LEVEL and STATUS
    #600000;
    ss_n = 0; #200; xfer(8'hA4, r); xfer(8'hA3, r); $display("level=%0d", r);
    if (r !== 8'd32) begin $display("FAIL level %0d", r); errors = errors + 1; end
    xfer(8'h00, r); $display("status=%b", r); #200; ss_n = 1;
    if (r[3:0] !== 4'hF || r[7:6] !== 2'b00) begin $display("FAIL status"); errors = errors + 1; end
    // burst of 16 bytes
    #500; ss_n = 0; #200;
    xfer(8'hA1, r);
    for (k = 0; k < 16; k = k + 1) xfer(k == 15 ? 8'h00 : 8'hA1, b[k]);
    #200; ss_n = 1;
    nz = 0; for (k = 0; k < 16; k = k + 1) begin $write("%02h ", b[k]); if (b[k] != 0) nz = nz + 1; end
    $display("");
    if (nz < 12) begin $display("FAIL burst looks constant"); errors = errors + 1; end
    // level should have dropped by 16 (plus a little refill)
    #500; ss_n = 0; #200; xfer(8'hA4, r); xfer(8'h00, r); #200; ss_n = 1;
    $display("level after burst=%0d", r);
    // CLEAR flushes
    #500; ss_n = 0; #200; xfer(8'hA5, r); xfer(8'h00, r); xfer(8'hA4, r); xfer(8'h00, r); #200; ss_n = 1;
    $display("level right after clear=%0d", r);
    if (r > 8'd2) begin $display("FAIL clear"); errors = errors + 1; end
    if (errors == 0) $display("PASS"); else $display("FAILED %0d", errors);
    $finish;
  end
  initial begin #12000000; $display("TIMEOUT"); $finish; end
endmodule
