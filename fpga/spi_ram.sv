/*
SPI RAM slave in block RAM, for the core's io master (../src/io.sv): 23LC512 /
APS6404 framing, mode 0, READ 0x03 / WRITE 0x02, 16- or 24-bit address,
sequential bytes. 2^(AW+1) bytes; the address wraps (upper bits ignored).

Runs on the core clock, so it sees every SCK edge as a level change between
two clocks (io makes SCK = clk / 2 from a flop). It samples MOSI the clock
after SCK rises and puts the next MISO bit out at the same time, one clock
before io samples it.

Memory is 16-bit words: word w = {byte 2w, byte 2w+1}. The word holding the
first data byte is read as soon as every address bit but the last is in, so
the first MISO bit is ready right after the last address bit.

Handshake (hs_en): hs_ack rises hs_delay clocks after the header and falls as
soon as CS_N rises.

Port B: host access, 1 clk read latency, byte write enables.
*/

`default_nettype none

module spi_ram #(
    parameter int AW = 15  // word address width: 2^15 words = 64 KB
)(
    input  wire           clk,

    // SPI (core clock domain)
    input  wire           cs_n,
    input  wire           sck,
    input  wire           mosi,
    output logic          miso,
    input  wire           addr24,
    input  wire           hs_en,
    input  wire  [7:0]    hs_delay,
    output logic          hs_ack,

    // events
    output logic          rd_hdr,    // pulse: READ header received
    output logic [23:0]   hdr_addr,  // its byte address
    output logic          txn_end,   // pulse: CS_N rose

    // host port
    input  wire  [AW-1:0] b_addr,
    input  wire  [1:0]    b_we,      // [1] = high byte (even address)
    input  wire  [15:0]   b_din,
    output logic [15:0]   b_dout
);
    localparam logic [7:0] CMD_READ  = 8'h03;
    localparam logic [7:0] CMD_WRITE = 8'h02;

    // ---------------------------------------------------------------- RAM
    (* ram_style = "block" *) logic [15:0] mem [2**AW];

    logic [AW-1:0] a_addr, pa;
    logic [1:0]    a_we;
    logic [15:0]   a_din, a_dout;

    always_ff @(posedge clk) begin
        if (a_we[0]) mem[a_addr][7:0]  <= a_din[7:0];
        if (a_we[1]) mem[a_addr][15:8] <= a_din[15:8];
        a_dout <= mem[a_addr];
    end

    always_ff @(posedge clk) begin
        if (b_we[0]) mem[b_addr][7:0]  <= b_din[7:0];
        if (b_we[1]) mem[b_addr][15:8] <= b_din[15:8];
        b_dout <= mem[b_addr];
    end

    // ---------------------------------------------------------------- slave
    logic        prev_sck, active, in_data;
    logic [6:0]  n;         // rising SCK edges since CS_N fell (wraps in data)
    logic [7:0]  cmd;
    logic [23:0] asr;       // address shift register
    logic [15:0] ptr;       // read: next byte to load; write: next byte to write
    logic [7:0]  cur;       // byte being sent
    logic [7:0]  wb;        // byte being received
    logic [6:0]  hdr;       // header bits: 8 + 16 | 24
    logic [8:0]  hs_cnt;
    logic        hs_wait;

    logic        rise;
    logic [23:0] a_next;
    logic [7:0]  wbyte, nbyte;

    assign hdr    = addr24 ? 7'd32 : 7'd24;
    assign rise   = !cs_n && sck && !prev_sck;
    assign a_next = {asr[22:0], mosi};
    assign wbyte  = {wb[6:0], mosi};
    assign nbyte  = ptr[0] ? a_dout[7:0] : a_dout[15:8];

    // port A: SPI write of a whole byte, else read of word pa
    always_comb begin
        a_we   = 2'b00;
        a_din  = {wbyte, wbyte};
        a_addr = pa;
        if (rise && in_data && cmd == CMD_WRITE && n[2:0] == 3'd7) begin
            a_we   = ptr[0] ? 2'b01 : 2'b10;
            a_addr = ptr[AW:1];
        end
    end

    always_ff @(posedge clk) begin
        rd_hdr  <= 1'b0;
        txn_end <= 1'b0;
        prev_sck <= cs_n ? 1'b0 : sck;

        if (cs_n) begin
            if (active) txn_end <= 1'b1;
            active  <= 1'b0;
            in_data <= 1'b0;
            n       <= '0;
            cmd     <= '0;
            asr     <= '0;
            hs_ack  <= 1'b0;
            hs_wait <= 1'b0;
        end else begin
            active <= 1'b1;

            if (rise) begin
                n <= n + 1'b1;
                if (!in_data) begin
                    if (n < 7'd8) cmd <= {cmd[6:0], mosi};
                    else          asr <= a_next;

                    // all address bits but the last: fetch the first word
                    if (n == hdr - 7'd2) pa <= a_next[AW-1:0];

                    if (n == hdr - 7'd1) begin
                        in_data <= 1'b1;
                        if (cmd == CMD_READ) begin
                            cur      <= a_next[0] ? a_dout[7:0] : a_dout[15:8];
                            miso     <= a_next[0] ? a_dout[7]   : a_dout[15];
                            ptr      <= a_next[15:0] + 1'b1;
                            pa       <= AW'((a_next[15:0] + 1'b1) >> 1);
                            rd_hdr   <= 1'b1;
                            hdr_addr <= a_next;
                        end else begin
                            ptr <= a_next[15:0];
                        end
                        if (hs_en) begin
                            hs_cnt  <= {1'b0, hs_delay};
                            hs_wait <= 1'b1;
                        end
                    end
                end else if (cmd == CMD_READ) begin
                    // master just took bit n[2:0] of cur: present the next
                    if (n[2:0] == 3'd7) begin
                        cur  <= nbyte;
                        miso <= nbyte[7];
                        ptr  <= ptr + 1'b1;
                        pa   <= AW'((ptr + 1'b1) >> 1);
                    end else begin
                        miso <= cur[3'd6 - n[2:0]];
                    end
                end else if (cmd == CMD_WRITE) begin
                    wb <= wbyte;
                    if (n[2:0] == 3'd7) ptr <= ptr + 1'b1;
                end
            end

            if (hs_wait) begin
                if (hs_cnt == 0) begin
                    hs_ack  <= 1'b1;
                    hs_wait <= 1'b0;
                end else begin
                    hs_cnt <= hs_cnt - 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire
