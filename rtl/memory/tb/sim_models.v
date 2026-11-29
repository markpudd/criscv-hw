// ---------------------------------------------------------------------------
// Simulation-only behavioural models for memcache's RAMs.
// Interfaces are inferred from how memcache.v instantiates them:
//   - iram:     single-port, synchronous read (q valid the cycle after address)
//   - cache_hw: true dual-port; w side = 32-bit words {set,offset},
//               h side = 16-bit halfwords {set,beat}; halfword 0 = low 16 bits
// Both power up to zero, like M9K contents after configuration.
// To run against your real iram/cache_hw instead, leave this file out of the
// compile and add Quartus' altera_mf.v (or your Vivado sources).
// ---------------------------------------------------------------------------

module iram #(parameter ADDR_W = 7, DEPTH_W = 7, NB_COL = 1, COL_W = 16,
              parameter LPM_HINT = "")
  (input  wire                      clock,
   input  wire [ADDR_W-1:0]         address,
   input  wire [NB_COL-1:0]         byteena,
   input  wire [NB_COL*COL_W-1:0]   data,
   input  wire                      wren,
   output reg  [NB_COL*COL_W-1:0]   q);

  reg [NB_COL*COL_W-1:0] mem [0:(1<<DEPTH_W)-1];
  integer i;
  initial for (i = 0; i < (1<<DEPTH_W); i = i + 1) mem[i] = 0;

  always @(posedge clock) begin
    if (wren) mem[address] <= data;
    q <= mem[address];                 // old-data read-during-write
  end
endmodule


module cache_hw
  (input  wire        clock,
   input  wire        burst,
   input  wire [10:0] w_address,
   input  wire [3:0]  w_be,
   input  wire [31:0] w_data,
   input  wire        w_wren,
   output reg  [31:0] w_q,
   input  wire [11:0] h_address,
   input  wire [15:0] h_data,
   input  wire        h_wren,
   output reg  [15:0] h_q);

  reg [31:0] mem [0:2047];
  integer i;
  initial for (i = 0; i < 2048; i = i + 1) mem[i] = 0;

  wire [10:0] h_word = h_address[11:1];

  always @(posedge clock) begin
    if (w_wren) begin
      if (w_be[0]) mem[w_address][7:0]   <= w_data[7:0];
      if (w_be[1]) mem[w_address][15:8]  <= w_data[15:8];
      if (w_be[2]) mem[w_address][23:16] <= w_data[23:16];
      if (w_be[3]) mem[w_address][31:24] <= w_data[31:24];
    end
    if (h_wren) begin
      if (h_address[0]) mem[h_word][31:16] <= h_data;
      else              mem[h_word][15:0]  <= h_data;
    end
    w_q <= mem[w_address];
    h_q <= h_address[0] ? mem[h_word][31:16] : mem[h_word][15:0];
  end
endmodule
