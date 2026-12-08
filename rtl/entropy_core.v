// Noise source -> sampler -> parity extractor -> byte assembler, plus the two
// continuous health tests from NIST SP 800-90B (repetition count, adaptive
// proportion) run on the un-extracted samples.
//
//  rings (4 different lengths) --2 FF sync--> XOR = x (one sample per clk)
//  x is XOR-folded over WIN consecutive clocks -> 1 extracted bit
//  von Neumann debias of the extracted bits (~1/4 survive)
//  8 debiased bits -> byte_valid/byte
//
// Health tests look at one x sample per window (the first), claiming only
// H >= 0.5 bit/sample:  RCT cutoff 41, APT (W=1024) cutoff 793, both at
// alpha = 2^-20.
`default_nettype none

module entropy_core #(
  parameter WIN = 16        // power of two, extractor window in clocks
) (
  input  wire       clk,
  input  wire       rst_n,
  input  wire       clear_fail,
  output reg  [3:0] alive,        // ring i has toggled at least once
  output reg        rct_fail,
  output reg        apt_fail,
  output reg  [7:0] raw_byte,     // last 8 un-extracted samples, 1 per window
  output reg        byte_valid,
  output reg  [7:0] byte_out
);
  localparam WB = $clog2(WIN);

  wire [3:0] ring;
  ring_osc #(.N(3),  .SEED(32'h1badb002)) r0 (.clk(clk), .en(rst_n), .out(ring[0]));
  ring_osc #(.N(5),  .SEED(32'hdeadbeef)) r1 (.clk(clk), .en(rst_n), .out(ring[1]));
  ring_osc #(.N(7),  .SEED(32'h8badf00d)) r2 (.clk(clk), .en(rst_n), .out(ring[2]));
  ring_osc #(.N(11), .SEED(32'hcafebabe)) r3 (.clk(clk), .en(rst_n), .out(ring[3]));

  reg [3:0] s1 = 4'd0, s2 = 4'd0, s3 = 4'd0;
  always @(posedge clk) begin s1 <= ring; s2 <= s1; s3 <= s2; end
  wire x = ^s2;

  // ---- extractor ----
  reg [WB-1:0] w = 0;
  reg          par = 1'b0, first = 1'b0;
  reg          bit_valid = 1'b0, bit_out = 1'b0, samp = 1'b0;
  reg          vn_ph = 1'b0, vn_a = 1'b0, vn_v = 1'b0, vn_b = 1'b0;
  reg  [2:0]   bcnt = 3'd0;
  reg  [7:0]   bsr  = 8'd0;

  always @(posedge clk) begin
    bit_valid  <= 1'b0;
    byte_valid <= 1'b0;
    vn_v       <= 1'b0;
    if (!rst_n) begin
      w <= 0; par <= 1'b0; bcnt <= 3'd0; alive <= 4'd0;
    end else begin
      alive <= alive | (s2 ^ s3);
      w <= w + 1'b1;
      if (w == 0) begin par <= x; first <= x; end
      else        par <= par ^ x;
      if (w == WIN-1) begin
        bit_out   <= par ^ x;
        samp      <= first;
        bit_valid <= 1'b1;
      end
      // von Neumann debias: pairs 01 -> 0, 10 -> 1, 00/11 dropped. Removes any
      // constant (or slowly drifting) bias of the extracted bits.
      if (bit_valid) begin
        vn_ph <= ~vn_ph;
        if (!vn_ph) vn_a <= bit_out;
        else if (vn_a != bit_out) begin vn_v <= 1'b1; vn_b <= vn_a; end
      end
      if (vn_v) begin
        bsr  <= {bsr[6:0], vn_b};
        bcnt <= bcnt + 3'd1;
        if (bcnt == 3'd7) begin
          byte_out   <= {bsr[6:0], vn_b};
          byte_valid <= 1'b1;
        end
      end
    end
  end

  // ---- raw sample shift register (for host-side analysis) ----
  always @(posedge clk) if (bit_valid) raw_byte <= {raw_byte[6:0], samp};

  // ---- repetition count test ----
  reg       rct_last = 1'b0;
  reg [6:0] rct_cnt  = 7'd1;
  // ---- adaptive proportion test ----
  reg [9:0] apt_n   = 10'd0;
  reg [9:0] apt_hit = 10'd0;
  reg       apt_ref = 1'b0;

  always @(posedge clk) begin
    if (!rst_n || clear_fail) begin
      rct_fail <= 1'b0; apt_fail <= 1'b0;
      rct_cnt <= 7'd1; apt_n <= 10'd0; apt_hit <= 10'd0;
    end else if (bit_valid) begin
      // RCT
      rct_last <= samp;
      if (samp == rct_last) begin
        rct_cnt <= rct_cnt + 7'd1;
        if (rct_cnt + 7'd1 >= 7'd41) rct_fail <= 1'b1;
      end else rct_cnt <= 7'd1;
      // APT: first sample of a window is the reference, count matches in the next 1023
      if (apt_n == 10'd0) begin
        apt_ref <= samp; apt_hit <= 10'd1; apt_n <= 10'd1;
      end else begin
        apt_n <= apt_n + 10'd1;               // wraps to 0 after 1023 -> new window
        if (samp == apt_ref) begin
          apt_hit <= apt_hit + 10'd1;
          if (apt_hit + 10'd1 >= 10'd793) apt_fail <= 1'b1;
        end
      end
    end
  end
endmodule
