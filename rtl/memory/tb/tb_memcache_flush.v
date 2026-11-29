// ---------------------------------------------------------------------------
// tb_memcache_flush.v -- self-checking testbench for the memcache flush walk
//
// Run (Icarus):
//   iverilog -g2012 -o tb tb_memcache_flush.v memcache.v sim_models.v && vvp tb
//
// Prints one "TESTBENCH PASS" or "TESTBENCH FAIL: <n> errors" line at the end.
//
// ADAPT:
//  * Ports flush_req / flush_done must exist on memcache (names as below).
//  * The SDRAM model's burst timing is inferred from memcache's counters:
//      - read : sd_data_bursting high 33 cycles, beat i on sd_read_data in
//               burst cycle i+1   (LOAD_PAGE exits at a_count == 31)
//      - write: sd_data_bursting high 34 cycles, beat i sampled from
//               sd_write_data in burst cycle i+2 (READ_DELAY = 2)
//    If sdramburst differs, change sdram_model below; the flush checks
//    (which lines, how many, dirty cleared) don't depend on it, but the data
//    compares do.
//  * Halfword order: beat 0 = low 16 bits of word 0 (little endian).
// ---------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_memcache_flush;

  // ---------------- clock / reset ----------------
  reg clk = 0;
  always #5 clk = ~clk;
  reg reset = 0;                       // active low, as in memcache

  // ---------------- DUT ----------------
  reg         ce = 0, rw_req = 0, rw = 0, flush_req = 0;
  reg  [31:0] address = 0, write_data = 0;
  reg  [3:0]  be = 4'hf;
  wire [31:0] read_data;
  wire        data_valid, busy, flush_done;

  wire [31:0] sd_address;
  wire        sd_rw_req, sd_rw;
  wire [15:0] sd_write_data;
  reg  [15:0] sd_read_data = 0;
  wire [7:0]  sd_burst_len;
  reg         sd_data_bursting = 0;

  memcache dut(
    .clk(clk), .ce(ce), .reset(reset),
    .address(address), .be(be), .rw_req(rw_req), .rw(rw),
    .write_data(write_data), .read_data(read_data),
    .data_valid(data_valid), .busy(busy),
    .flush_req(flush_req), .flush_done(flush_done),
    .sd_address(sd_address), .sd_rw_req(sd_rw_req), .sd_rw(sd_rw),
    .sd_write_data(sd_write_data), .sd_read_data(sd_read_data),
    .sd_burst_len(sd_burst_len), .sd_data_bursting(sd_data_bursting));

  // ---------------- bookkeeping ----------------
  integer errors = 0;
  integer cycle  = 0;
  always @(posedge clk) cycle <= cycle + 1;

  task fail(input [8*96-1:0] msg);
    begin
      errors = errors + 1;
      $display("  FAIL @%0d: %0s", cycle, msg);
    end
  endtask

  // ---------------- SDRAM model ----------------
  localparam SD_HW   = 1 << 20;        // 2 MB of 16-bit halfwords
  localparam SD_LAT  = 3;              // cycles from request to first burst cycle
  reg  [15:0] sdram [0:SD_HW-1];

  function [15:0] init_pat(input integer hw);
    init_pat = hw[15:0] ^ 16'h5A5A ^ {hw[19:16], 12'h000};
  endfunction

  integer i;
  initial for (i = 0; i < SD_HW; i = i + 1) sdram[i] = init_pat(i);

  // transaction log
  integer      ntx = 0;
  reg [31:0]   tx_addr [0:255];
  reg          tx_wr   [0:255];

  reg  [1:0]  sd_st = 0;
  reg  [19:0] sd_base;
  reg         sd_isw;
  integer     sd_lat, sd_cnt;

  always @(posedge clk) begin
    case (sd_st)
      0: if (sd_rw_req) begin
           if (sd_address[31:21] != 0 || sd_address[5:0] != 0)
             fail("sd_address out of model range or not line aligned");
           sd_base <= sd_address[20:1];
           sd_isw  <= sd_rw;
           tx_addr[ntx] <= sd_address;
           tx_wr[ntx]   <= sd_rw;
           ntx     <= ntx + 1;
           sd_lat  <= SD_LAT;
           sd_st   <= 1;
         end
      1: if (sd_lat == 0) begin
           sd_st <= 2; sd_data_bursting <= 1; sd_cnt <= 0;
           sd_read_data <= 16'hDEAD;
         end else sd_lat <= sd_lat - 1;
      2: begin
           if (sd_isw) begin
             if (sd_cnt >= 2) sdram[sd_base + sd_cnt - 2] <= sd_write_data;
           end else
             sd_read_data <= sdram[sd_base + sd_cnt];
           if (sd_cnt == (sd_isw ? 33 : 32)) begin
             sd_data_bursting <= 0; sd_st <= 3;
           end
           sd_cnt <= sd_cnt + 1;
         end
      3: if (!sd_rw_req) sd_st <= 0;   // controller waits for request to drop
    endcase
  end

  // ---------------- golden memory (what the CPU believes) ----------------
  reg [15:0] gold [0:SD_HW-1];
  initial for (i = 0; i < SD_HW; i = i + 1) gold[i] = init_pat(i);

  function [31:0] gold_word(input [31:0] a);
    gold_word = {gold[a[20:1] + 1], gold[a[20:1]]};
  endfunction

  function [31:0] mk_addr(input [14:0] tag, input [6:0] set, input [3:0] off);
    mk_addr = {4'h0, tag, set, off, 2'b00};
  endfunction

  // ---------------- invariant monitors ----------------
  always @(posedge clk) if (reset) begin
    if (dut.flushing && data_valid)
      fail("data_valid asserted during flush");
    if (dut.flushing && sd_rw_req && !sd_rw)
      fail("SDRAM read issued during flush");
  end

  // ---------------- CPU-side tasks (drive on negedge) ----------------
  localparam TIMEOUT = 2000;

  task cpu_access(input [31:0] a, input w, input [31:0] wd, output [31:0] rd);
    integer t;
    begin
      @(negedge clk);
      address = a; rw = w; write_data = wd; ce = 1; rw_req = 1;
      t = 0;
      @(negedge clk);
      while (!data_valid && t < TIMEOUT) begin @(negedge clk); t = t + 1; end
      if (t >= TIMEOUT) fail("cpu access timed out");
      rd = read_data;
      @(posedge clk);                  // hold request through the edge that
      #1 rw_req = 0; ce = 0; rw = 0;   // commits the write / ends the cycle
      @(negedge clk);
      if (busy) begin
        @(negedge clk);
        if (busy) fail("cache not idle after access");
      end
    end
  endtask

  task cpu_read_check(input [31:0] a);
    reg [31:0] d;
    begin
      cpu_access(a, 0, 0, d);
      if (d !== gold_word(a)) begin
        $display("        addr %08h got %08h expected %08h", a, d, gold_word(a));
        fail("read data mismatch");
      end
    end
  endtask

  task cpu_write(input [31:0] a, input [31:0] d);
    reg [31:0] dummy;
    begin
      cpu_access(a, 1, d, dummy);
      gold[a[20:1]]     = d[15:0];
      gold[a[20:1] + 1] = d[31:16];
    end
  endtask

  integer flush_cycles;
  task do_flush;
    integer t, t0;
    begin
      @(negedge clk);
      flush_req = 1;
      t0 = cycle; t = 0;
      while (!flush_done && t < 20000) begin @(negedge clk); t = t + 1; end
      if (t >= 20000) fail("flush never completed (hang)");
      flush_cycles = cycle - t0;
      flush_req = 0;
      @(negedge clk);
      if (busy) fail("cache busy after flush_done");
      if (dut.flushing) fail("flushing still set after flush_done");
    end
  endtask

  // check that the logged transactions [first, ntx) are exactly 'exp' writes,
  // in any order, to the given line base addresses
  task expect_writes(input integer first, input integer n,
                     input [31:0] l0, input [31:0] l1,
                     input [31:0] l2, input [31:0] l3);
    integer k, hits;
    reg [31:0] lines [0:3];
    begin
      lines[0] = l0; lines[1] = l1; lines[2] = l2; lines[3] = l3;
      if (ntx - first != n) begin
        $display("        expected %0d SDRAM transactions, saw %0d", n, ntx - first);
        fail("wrong number of write-backs");
      end
      for (k = first; k < ntx; k = k + 1) begin
        if (!tx_wr[k]) fail("unexpected SDRAM read");
        hits = 0;
        for (i = 0; i < n; i = i + 1)
          if (tx_addr[k] == {lines[i][31:6], 6'h0}) hits = hits + 1;
        if (hits != 1) begin
          $display("        unexpected/duplicate write-back to %08h", tx_addr[k]);
          fail("write-back address");
        end
      end
    end
  endtask

  task check_line_in_sdram(input [31:0] a);
    integer h, base;
    begin
      base = {a[20:6], 5'b0};
      for (h = 0; h < 32; h = h + 1)
        if (sdram[base + h] !== gold[base + h]) begin
          $display("        line %08h halfword %0d: sdram %04h gold %04h",
                   {a[31:6], 6'h0}, h, sdram[base + h], gold[base + h]);
          fail("SDRAM contents wrong after write-back");
          h = 32;
        end
    end
  endtask

  // ---------------- test sequence ----------------
  reg [31:0] A, B, C, D, E, F;
  integer mark;

  initial begin
    $dumpfile("tb_memcache_flush.vcd");
    $dumpvars(0, tb_memcache_flush);

    A = mk_addr(15'd1,  7'd5,   4'd3);    // set 5, way a
    B = mk_addr(15'd2,  7'd5,   4'd7);    // set 5, way b (both ways dirty)
    C = mk_addr(15'd4,  7'd127, 4'd15);   // last set
    D = mk_addr(15'd1,  7'd0,   4'd0);    // first set
    E = mk_addr(15'd3,  7'd9,   4'd0);    // stays clean
    F = mk_addr(15'd3,  7'd5,   4'd0);    // third tag in set 5 -> eviction

    repeat (3) @(negedge clk);
    reset = 1;
    repeat (2) @(negedge clk);

    // T1 -----------------------------------------------------------------
    $display("T1: flush of a cold cache writes nothing");
    mark = ntx;
    do_flush;
    expect_writes(mark, 0, 0, 0, 0, 0);
    $display("    %0d cycles", flush_cycles);

    // T2 -----------------------------------------------------------------
    $display("T2: dirty lines in set 0, 127 and both ways of set 5 are written back");
    cpu_read_check(A); cpu_read_check(B); cpu_read_check(C);
    cpu_read_check(D); cpu_read_check(E);
    cpu_write(A, 32'hAAAA_0001);
    cpu_write(B, 32'hBBBB_0002);
    cpu_write(C, 32'hCCCC_0003);
    cpu_write(D, 32'hDDDD_0004);
    cpu_write(D + 60, 32'hDDDD_00FF);     // last word of D's line
    mark = ntx;
    do_flush;
    expect_writes(mark, 4, A, B, C, D);
    check_line_in_sdram(A); check_line_in_sdram(B);
    check_line_in_sdram(C); check_line_in_sdram(D);
    check_line_in_sdram(E);
    $display("    %0d cycles", flush_cycles);

    // T3 -----------------------------------------------------------------
    $display("T3: second flush writes nothing (dirty bits cleared)");
    mark = ntx;
    do_flush;
    expect_writes(mark, 0, 0, 0, 0, 0);

    // T4 -----------------------------------------------------------------
    $display("T4: lines stay valid after flush (hits, correct data)");
    mark = ntx;
    cpu_read_check(A); cpu_read_check(B); cpu_read_check(C);
    cpu_read_check(D); cpu_read_check(D + 60);
    if (ntx != mark) fail("reads after flush missed the cache");

    // T5 -----------------------------------------------------------------
    $display("T5: normal miss with dirty victim still stores then loads");
    cpu_write(A, 32'h1234_5678);          // A's way is the LRU victim in set 5
    mark = ntx;
    cpu_read_check(F);                    // evicts A
    if (ntx - mark != 2 || !tx_wr[mark] || tx_wr[mark+1] ||
        tx_addr[mark] != {A[31:6], 6'h0} || tx_addr[mark+1] != {F[31:6], 6'h0})
      fail("expected write-back of A then refill of F");
    check_line_in_sdram(A);
    cpu_read_check(A);                    // refill A from SDRAM, new data

    // --------------------------------------------------------------------
    repeat (5) @(negedge clk);
    if (errors == 0) $display("TESTBENCH PASS");
    else             $display("TESTBENCH FAIL: %0d errors", errors);
    $finish;
  end

  initial begin
    #2_000_000;
    $display("TESTBENCH FAIL: global timeout");
    $finish;
  end

endmodule
