module memcache(input clk,
                  input wire  ce,
                  input reset,
                  input wire [31:0] address,
                  input wire [3:0] be,
                  input wire  rw_req,
                  input wire  rw,
                  input wire[31:0] write_data,
                  output wire[31:0] read_data,
                  output data_valid,
                  output busy,
                  input wire  flush_req,
                  output wire  flush_done,

                  output wire	[31:0]  sd_address,
                  output wire sd_rw_req,
                  output wire  sd_rw,
                  output wire[15:0] sd_write_data,
                  input wire[15:0] sd_read_data,
                  output wire[7:0] sd_burst_len,
                  input wire sd_data_bursting);

  localparam 	 IDLE = 4'd0,
               REQUEST = 4'd1,
               CACHE_CHECK = 4'd2 ,
               STORE_PAGE = 4'd4 ,
               LOAD_PAGE = 4'd5,
               DATA_FINISH = 4'd6,
               CACHE_CHECK_PRE= 4'd8,
               CACHE_CHECK_PRE2= 4'd9,
               LOAD_PREP=4'd10,
               UPDATE_CL=4'd11,
              FLUSH_START=4'd13,
              FLUSH_READ=4'd14,
              FLUSH_CHECK=4'd15,
              FLUSH_NEXT=4'd3,
              FLUSH_CLEAN=4'd7,
              FLUSH_DONE=4'd12;


  // Cache page size
  localparam   PAGE_SIZE=31;  // SDRAM is 16 bit so this is 32 * 16 bit, 16 32 bit words
  // Total chahe row (x2 as 2 associative)
  localparam   CACHE_SIZE=128;


  localparam READ_DELAY=2;
  reg [4:0] nState;
  reg [4:0] cState;

  wire [3:0] cache_offset;
  wire [6:0] cache_set;
  wire [14:0] cache_tag;
  wire [31:0] c_q;
  wire [31:0] c_data;

  reg [15:0] latched;



  wire [10:0]  c_address;
  wire [11:0] cache_data_base;
  wire [11:0] cache_data_base_rl;
  wire [11:0] cache_data_address;
  reg [5:0] a_count;

  wire c_wren;

  wire [3:0]c_be;

  wire [6:0]  cl_address;
  wire cl_wren;
  wire [3:0]cl_be;

  wire cache_hit_set;
  wire cache_hit0;
  wire cache_hit1;

  //  Associative arrays
  wire ac_wren[1:0];
  wire acc_wren[1:0];
  wire [31:0] ac_q[1:0];


  wire [15:0] h_q[1:0];


  reg [14:0] old_tag;
  reg tag_index;
  reg tag_hit;

  reg replace_index;


  reg  [6:0] flush_set;
  reg        flushing;            // set in FLUSH_START, cleared in FLUSH_DONE
  wire [6:0] cur_set = flushing ? flush_set : cache_set;


  assign sd_burst_len = 8'd31;


  //  Cache Lookup
  assign cache_offset = address[5:2];
  assign cache_set = address[12:6];
  // Reduce total available ram to 1GB as
  // sdram width is 16 and we don't want do 2 reads
  // On systems requiring more than 1GB we would proabaly have a wider dq
  // TODO work out rational behind this......
  assign cache_tag = address[27:13];


  //  Cache access
  assign cache_data_base =  {cur_set,4'b0}; // | tag_index;
  assign cache_data_base_rl =  {cur_set,5'b0}; // | tag_index;
  assign cache_data_address =  cache_data_base+cache_offset;

  assign read_data = c_q ;

  assign cl_address = cur_set; //,1'b0};

  // Update tags on completion

  reg [14:0] tag_q;
  always @(posedge clk) tag_q <= cache_tag;

  //assign cache_hit0 = (tag_q == cl_q[0][15:1]);
  //assign cache_hit1 = (tag_q == cl_q[1][15:1]);
  assign cache_hit_set = cache_hit0 ? 1'b0 : 1'b1;

  assign ac_wren[0] = (rw & data_valid & ~cache_hit_set);
  assign ac_wren[1] =  (rw & data_valid & cache_hit_set);

  assign c_q=ac_q[cache_hit_set];

  assign data_valid =(cState == DATA_FINISH) || (cState==CACHE_CHECK && (cache_hit0 || cache_hit1));
  assign busy=(cState  != IDLE);
  assign c_address = cache_data_address;
  assign c_data =write_data;

  // Cache refresh

  wire burst = (cState  == LOAD_PAGE) | (cState  == STORE_PAGE);

  assign sd_rw_req= (cState  == LOAD_PAGE) |(cState  == STORE_PAGE);
  assign c_be = (cState != LOAD_PAGE && cState != STORE_PAGE)  ? be : 4'b1111;
  assign acc_wren[0] = (cState == LOAD_PAGE) & sd_data_bursting & ~replace_index;
  assign acc_wren[1] = (cState == LOAD_PAGE) & sd_data_bursting &  replace_index;
  assign sd_write_data = h_q[replace_index];
  assign sd_rw = (cState  == STORE_PAGE) ;





  wire [16:0] cl_data[1:0];
  wire [16:0] cl_q[1:0];
  // and COL_W(17) on both cachelookup iram instances

  assign cache_hit0 = (tag_q == cl_q[0][16:2]);
  assign cache_hit1 = (tag_q == cl_q[1][16:2]);

  // victim chosen combinationally so the miss decision can use its dirty bit
  wire victim       = cl_q[0][0] & ~cl_q[1][0];   // same policy as before
  wire victim_dirty = cl_q[victim][1];

  // write hit: mark that way dirty
  wire wr_hit = (cState == CACHE_CHECK) & data_valid & rw;

  wire fl_clean = (cState == FLUSH_CLEAN);

  assign cl_data[0] = fl_clean ?
         (~replace_index ? {cl_q[0][16:2], 1'b0, cl_q[0][0]} : cl_q[0]) :
         wr_hit ?
         (~cache_hit_set ? {cl_q[0][16:2], 1'b1, cl_q[0][0]} : cl_q[0]) :
         (~replace_index ? {cache_tag, 1'b0, 1'b1}            // refilled: clean, MRU
          : {cl_q[0][16:2], cl_q[0][1], 1'b0}); // other way: keep dirty
  assign cl_data[1] = fl_clean ?
         ( replace_index ? {cl_q[1][16:2], 1'b0, cl_q[1][0]} : cl_q[1]) :
         wr_hit ?
         ( cache_hit_set ? {cl_q[1][16:2], 1'b1, cl_q[1][0]} : cl_q[1]) :
         ( replace_index ? {cache_tag, 1'b0, 1'b1}
           : {cl_q[1][16:2], cl_q[1][1], 1'b0});

  assign cl_wren = (cState == UPDATE_CL) | wr_hit | fl_clean;
  assign flush_done = (cState == FLUSH_DONE);

  assign sd_address = (cState == STORE_PAGE) ? {4'h0, cl_q[replace_index][16:2], cur_set, 6'h0}
         : {4'h0, cache_tag, cache_set, 6'h0};


  cache_hw cache0(
             .clock(clk),
             .burst(burst),

             .w_address(c_address),
             .w_be(c_be),
             .w_data(c_data),
             .w_wren(ac_wren[0]),
             .w_q(ac_q[0]),

             .h_address( cache_data_base_rl+a_count[4:0]),
             .h_data(sd_read_data),
             .h_wren(acc_wren[0]),
             .h_q(h_q[0])
           );



  iram #(.ADDR_W(7), .DEPTH_W(7), .NB_COL(1), .COL_W(17),
         .LPM_HINT("ENABLE_RUNTIME_MOD=YES,INSTANCE_NAME=CLU0"))
       cachelookup0(.address(cl_address),
                    .clock(clk),
                    .byteena(1'b1),
                    .data(cl_data[0]),
                    .wren(cl_wren),
                    .q(cl_q[0]));

  iram #(.ADDR_W(7), .DEPTH_W(7), .NB_COL(1), .COL_W(17),
         .LPM_HINT("ENABLE_RUNTIME_MOD=YES,INSTANCE_NAME=CLU1"))
       cachelookup1(.address(cl_address),
                    .clock(clk),
                    .byteena(1'b1),
                    .data(cl_data[1]),
                    .wren(cl_wren),
                    .q(cl_q[1]));


  cache_hw cache1(
             .clock(clk),
             .burst(burst),

             .w_address(c_address),
             .w_be(c_be),
             .w_data(c_data),
             .w_wren(ac_wren[1]),
             .w_q(ac_q[1]),

             .h_address( cache_data_base_rl+a_count[4:0]),
             .h_data(sd_read_data),
             .h_wren(acc_wren[1]),
             .h_q(h_q[1])
           );

  // State machine change on clock edge, reset to IDLE
  always@(posedge clk)
  begin
    if(~reset)
    begin
      cState <= IDLE;
    end
    else
    begin
      cState <= nState;
    end
  end


  always@(posedge clk)
  begin
    if(~reset)
    begin
      flushing <= 1'b0;
      flush_set <= 7'd0;
    end
    else
    begin
    if (cState == FLUSH_START)
    begin
      flushing <= 1'b1;
      flush_set <= 7'd0;
    end
    if (cState == FLUSH_NEXT)
      flush_set <= flush_set + 7'd1;
    if (cState == FLUSH_DONE)
      flushing <= 1'b0;
    end
  end


  // Count the number of words read/written to/from SDRAM
  always@(posedge clk)
  begin
    if (cState == CACHE_CHECK)
    begin
      a_count       <= -6'd1;
      replace_index <= victim;
    end

    if (cState == FLUSH_CHECK)
    begin
      a_count       <= -6'd1;
      replace_index <= ~cl_q[0][1];   // way 0 if dirty, else way 1
    end

    if(cState ==  LOAD_PREP)
      a_count <=  -6'b1;
    else if(sd_data_bursting && (cState == LOAD_PAGE || cState == STORE_PAGE))
      a_count<=a_count+6'd1;
  end


  always@ ( * )
  begin
    nState = cState;
    case(cState)
      IDLE:
      begin
        if(flush_req)
          nState = FLUSH_START;
        else if(rw_req && ce)
          nState = CACHE_CHECK;
        else
          nState = IDLE ;
      end
      REQUEST:
      begin
        nState = CACHE_CHECK ;
      end
      CACHE_CHECK_PRE:
      begin      //  wait cl read
        nState = CACHE_CHECK ;
      end
      CACHE_CHECK:
      begin
        if (cache_hit0 || cache_hit1)
          nState = (rw_req && ce && !rw) ? CACHE_CHECK : IDLE;
        else
          nState = victim_dirty ? STORE_PAGE : LOAD_PREP;
      end
      // Cache miss swap out a page
      STORE_PAGE:
      begin
        if(a_count == PAGE_SIZE+READ_DELAY)
          nState = flushing ? FLUSH_CLEAN : LOAD_PREP;
        else
          nState = STORE_PAGE ;
      end
      LOAD_PREP:
      begin
        nState = LOAD_PAGE ;
      end
      LOAD_PAGE:
      begin
        if(a_count == PAGE_SIZE)
          nState = UPDATE_CL;
        else
          nState = LOAD_PAGE ;
      end
      UPDATE_CL:
      begin
        nState = REQUEST;
      end

      DATA_FINISH:
      begin
        if(~rw_req  )
          nState = IDLE ;
        else
          nState = DATA_FINISH ;
      end
      FLUSH_START:
      begin
        nState = FLUSH_READ;
      end
      FLUSH_READ:
      begin
        nState = FLUSH_CHECK;
      end
      FLUSH_CHECK:
      begin
        if (cl_q[0][1] | cl_q[1][1])
          nState = STORE_PAGE;
        else
          nState = FLUSH_NEXT;
      end
      FLUSH_CLEAN:
      begin

        nState = FLUSH_READ;
      end
      FLUSH_NEXT:
      begin
        if(flush_set == CACHE_SIZE-1)
          nState = FLUSH_DONE;
        else
          nState = FLUSH_READ;
      end
      FLUSH_DONE:
      begin
        nState = IDLE;
      end
    endcase

  end

endmodule