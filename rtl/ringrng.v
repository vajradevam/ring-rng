// ringrng - top level. SPI-controlled hardware entropy source.
//
// SPI commands (mode 0). The byte sent in frame k selects the reply in k+1,
// so a burst "A1 A1 ... A1 00" returns n bytes in frames 2..n+1.
//   0x00 NOP     -> 0x00
//   0xA0 PING    -> 0xC3
//   0xA1 GET     -> next entropy byte from the FIFO (0x00 if empty, no pop)
//   0xA2 RAW     -> last 8 un-extracted samples
//   0xA3 STATUS  -> {apt_fail, rct_fail, empty, full, alive[3:0]}
//   0xA4 LEVEL   -> bytes in FIFO (0..32)
//   0xA5 CLEAR   -> (reply 0x00) clears health failures and flushes the FIFO
//   0xA6 ID      -> 0x21
// While a health test is failing, the FIFO stops filling.
`default_nettype none

(* top *) module ringrng (
  (* iopad_external_pin, clkbuf_inhibit *) input  wire clk,
  (* iopad_external_pin *) output wire clk_en,
  (* iopad_external_pin *) input  wire spi_sck,
  (* iopad_external_pin *) input  wire spi_ss_n,
  (* iopad_external_pin *) input  wire spi_mosi,
  (* iopad_external_pin *) output wire spi_miso,
  (* iopad_external_pin *) output wire spi_miso_oe
);
  assign clk_en = 1'b1;

  reg [3:0] por = 4'hF;
  always @(posedge clk) if (por != 4'h0) por <= por - 4'h1;
  wire rst_n = (por == 4'h0);

  wire [3:0] alive;
  wire       rct_fail, apt_fail, byte_valid;
  wire [7:0] raw_byte, byte_out;
  wire       clear;

  entropy_core #(.WIN(16)) core (
    .clk(clk), .rst_n(rst_n), .clear_fail(clear),
    .alive(alive), .rct_fail(rct_fail), .apt_fail(apt_fail),
    .raw_byte(raw_byte), .byte_valid(byte_valid), .byte_out(byte_out)
  );

  wire [7:0] head; wire [5:0] count; wire empty, full, pop;
  fifo32 fifo (
    .clk(clk), .rst_n(rst_n), .flush(clear),
    .wr(byte_valid & ~rct_fail & ~apt_fail), .din(byte_out),
    .rd(pop), .head(head), .count(count), .empty(empty), .full(full)
  );

  wire [7:0] rx_byte; wire rx_strobe, tx_taken, active;
  reg  [7:0] cmd = 8'h00;
  reg  [7:0] tx_next;

  spi_target spi (
    .clk(clk), .rst_n(rst_n), .sck(spi_sck), .ss_n(spi_ss_n), .mosi(spi_mosi),
    .miso(spi_miso), .miso_oe(spi_miso_oe),
    .rx_byte(rx_byte), .rx_strobe(rx_strobe),
    .tx_next(tx_next), .tx_taken(tx_taken), .active(active)
  );

  always @(posedge clk) begin
    if (!active)        cmd <= 8'h00;
    else if (rx_strobe) cmd <= rx_byte;
  end

  assign pop   = tx_taken & (cmd == 8'hA1);
  // CLEAR takes effect once, when the byte after it is loaded
  assign clear = tx_taken & (cmd == 8'hA5);

  always @(*) begin
    case (cmd)
      8'hA0:   tx_next = 8'hC3;
      8'hA1:   tx_next = empty ? 8'h00 : head;
      8'hA2:   tx_next = raw_byte;
      8'hA3:   tx_next = {apt_fail, rct_fail, empty, full, alive};
      8'hA4:   tx_next = {2'b00, count};
      8'hA6:   tx_next = 8'h21;
      default: tx_next = 8'h00;
    endcase
  end
endmodule
