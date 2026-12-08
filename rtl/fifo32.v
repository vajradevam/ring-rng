// 32 x 8 synchronous FIFO, first-word-fall-through. Writes when full and reads
// when empty are ignored. `flush` empties it.
`default_nettype none

module fifo32 (
  input  wire       clk,
  input  wire       rst_n,
  input  wire       flush,
  input  wire       wr,
  input  wire [7:0] din,
  input  wire       rd,
  output wire [7:0] head,
  output wire [5:0] count,
  output wire       empty,
  output wire       full
);
  reg [7:0] mem [0:31];
  reg [4:0] wp = 5'd0, rp = 5'd0;
  reg [5:0] n  = 6'd0;
  assign count = n;
  assign empty = (n == 6'd0);
  assign full  = (n == 6'd32);
  assign head  = mem[rp];

  wire do_wr = wr & ~full;
  wire do_rd = rd & ~empty;

  always @(posedge clk) begin
    if (!rst_n || flush) begin
      wp <= 5'd0; rp <= 5'd0; n <= 6'd0;
    end else begin
      if (do_wr) begin mem[wp] <= din; wp <= wp + 5'd1; end
      if (do_rd) rp <= rp + 5'd1;
      n <= n + {5'd0, do_wr} - {5'd0, do_rd};
    end
  end
endmodule
