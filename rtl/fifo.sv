// Synchronous FIFO, D words of 32 bits
// Full and empty come from the registered count, i.e. the state at the start of the clock,
// so a push and a pop in the same clock never interfere
module fifo #(
  parameter int WIDTH = 32,
  parameter int unsigned D = 4
) (
  input  var logic          i_clk  ,
  input  var logic          i_rst  ,
  input  var logic          i_clr  , // empty the FIFO (enable, spec 3.3); wins over push and pop
  input  var logic          i_push , // accepted only when not full
  input  var logic [WIDTH-1:0] i_data ,
  input  var logic          i_pop  , // accepted only when not empty
  output var logic [WIDTH-1:0] o_head , // oldest word; don't care when empty (INFO 8)
  output var logic          o_full ,
  output var logic          o_empty
);
  localparam int unsigned PW = ((D > 1) ? ( $clog2(D) ) : ( 1 ));
  localparam int unsigned CW = $clog2(D + 1);

  // D and D - 1 sized to the count and pointer widths
  localparam logic        [CW-1:0] D_CNT  = D[CW - 1:0];
  localparam int unsigned          DM1    = D - 1;
  localparam logic        [PW-1:0] D_LAST = DM1[PW - 1:0];

  logic [WIDTH-1:0] mem    [D];
  logic [PW-1:0] rd_ptr    ;
  logic [PW-1:0] wr_ptr    ;
  logic [CW-1:0] count     ;

  logic push_ok; always_comb push_ok = i_push && !o_full;
  logic pop_ok ; always_comb pop_ok  = i_pop && !o_empty;

  always_comb o_full  = count == D_CNT;
  always_comb o_empty = count == 0;
  always_comb o_head  = mem[rd_ptr];

  function automatic logic [PW-1:0] next_ptr(
    input var logic [PW-1:0] p
  ) ;
    return ((p == D_LAST) ? ( 0 ) : ( p + 1 ));
  endfunction

  always_ff @ (posedge i_clk) begin
    if (i_rst) begin
      rd_ptr <= 0;
      wr_ptr <= 0;
      count  <= 0;
    end else if (i_clr) begin
      rd_ptr <= 0;
      wr_ptr <= 0;
      count  <= 0;
    end else begin
      if (push_ok) begin
        wr_ptr <= next_ptr(wr_ptr);
      end
      if (pop_ok) begin
        rd_ptr <= next_ptr(rd_ptr);
      end
      if (push_ok && !pop_ok) begin
        count <= count + 1;
      end else if (pop_ok && !push_ok) begin
        count <= count - 1;
      end
    end
  end

  always_ff @ (posedge i_clk) begin
    if (i_rst) begin
      mem <= '{default: 0};
    end else if (!i_clr && push_ok) begin
      mem[wr_ptr] <= i_data;
    end
  end
endmodule