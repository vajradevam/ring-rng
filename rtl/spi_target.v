// SPI target, mode 0 (CPOL=0, CPHA=0), MSB first, 8-bit frames.
//
// Everything is oversampled by the system clock (SCK/SS/MOSI go through
// 2-flop synchronisers), so SCK must be well below clk/4. MISO changes on the
// falling edge of SCK and is only driven while SS is low.
//
// Reply scheme: the byte received in frame k selects what is sent in frame
// k+1 (pipelining). The caller supplies `tx_next`, which must be stable a few
// clocks after `rx_strobe`; `tx_taken` pulses when that byte is loaded.
`default_nettype none

module spi_target (
  input  wire       clk,
  input  wire       rst_n,
  input  wire       sck,
  input  wire       ss_n,
  input  wire       mosi,
  output reg        miso,
  output wire       miso_oe,
  output reg  [7:0] rx_byte,
  output reg        rx_strobe,   // 1 clk, a full byte was received
  input  wire [7:0] tx_next,
  output reg        tx_taken,    // 1 clk, tx_next was loaded for the next frame
  output wire       active       // SS is low
);
  reg [2:0] sck_q = 3'b000;
  reg [2:0] ss_q  = 3'b111;
  reg [1:0] mosi_q = 2'b00;

  always @(posedge clk) begin
    sck_q  <= {sck_q[1:0], sck};
    ss_q   <= {ss_q[1:0], ss_n};
    mosi_q <= {mosi_q[0], mosi};
  end

  wire sck_s   = sck_q[1];
  wire rise    = sck_s & ~sck_q[2];
  wire fall    = ~sck_s & sck_q[2];
  assign active  = ~ss_q[1];
  assign miso_oe = active;

  reg [2:0] bitcnt = 3'd0;
  reg [7:0] rx_sh  = 8'd0;
  reg [7:0] tx_sh  = 8'd0;
  reg       reload = 1'b0;   // a byte just finished: load tx_next on next falling edge

  always @(posedge clk) begin
    rx_strobe <= 1'b0;
    tx_taken  <= 1'b0;
    if (!rst_n || !active) begin
      bitcnt <= 3'd0;
      reload <= 1'b0;
      tx_sh  <= 8'd0;
      miso   <= 1'b0;       // first frame of a transaction always reads 0x00
    end else begin
      if (rise) begin
        rx_sh  <= {rx_sh[6:0], mosi_q[1]};
        bitcnt <= bitcnt + 3'd1;
        if (bitcnt == 3'd7) begin
          rx_byte   <= {rx_sh[6:0], mosi_q[1]};
          rx_strobe <= 1'b1;
          reload    <= 1'b1;
        end
      end
      if (fall) begin
        if (reload) begin
          miso     <= tx_next[7];
          tx_sh    <= {tx_next[6:0], 1'b0};
          reload   <= 1'b0;
          tx_taken <= 1'b1;
        end else begin
          miso  <= tx_sh[7];
          tx_sh <= {tx_sh[6:0], 1'b0};
        end
      end
    end
  end
endmodule
