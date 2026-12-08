// Free-running ring oscillator: one NAND (gates the loop) + N-1 inverters.
// N must be odd. The loop is a deliberate combinational cycle; (* keep *)
// stops synthesis from collapsing it. Its frequency and jitter are what we
// harvest, so nothing here is timing-constrained.
//
// With -DSIM the loop is replaced by an xorshift generator (a zero-delay
// loop cannot be simulated).
`default_nettype none

module ring_osc #(
  parameter N    = 5,
  parameter SEED = 32'h1
) (
  input  wire clk,   // only used by the simulation model
  input  wire en,
  output wire out
);
`ifdef SIM
  reg [31:0] x = SEED;
  always @(posedge clk) x <= x ^ (x << 13) ^ ((x ^ (x << 13)) >> 17)
                               ^ ((x ^ (x << 13) ^ ((x ^ (x << 13)) >> 17)) << 5);
  assign out = en & x[0];
`else
  (* keep *) wire [N-1:0] n;
  assign n[0] = ~(n[N-1] & en);
  genvar i;
  generate
    for (i = 1; i < N; i = i + 1) begin : stage
      assign n[i] = ~n[i-1];
    end
  endgenerate
  assign out = n[N-1];
`endif
endmodule
