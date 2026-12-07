/*
8N1 UART, DIV clocks per bit (DIV >= 4).
*/

`default_nettype none

module uart_rx #(
    parameter int DIV = 10
)(
    input  wire        clk,
    input  wire        rst,
    input  wire        rx,     // asynchronous
    output logic [7:0] data,
    output logic       valid   // one-clk pulse
);
    localparam int CW = $clog2(DIV + 1);

    logic [1:0]    sync = 2'b11;
    logic          busy;
    logic [CW-1:0] cnt;
    logic [3:0]    bitn;
    logic [7:0]    sh;
    logic          r;

    always_ff @(posedge clk) sync <= {sync[0], rx};
    assign r = sync[1];

    always_ff @(posedge clk) begin
        valid <= 1'b0;
        if (rst) begin
            busy <= 1'b0;
            cnt  <= '0;
            bitn <= '0;
        end else if (!busy) begin
            if (!r) begin
                // start bit: wait half a bit, then sample every DIV clocks
                busy <= 1'b1;
                cnt  <= CW'(DIV / 2 - 1);
                bitn <= '0;
            end
        end else if (cnt != 0) begin
            cnt <= cnt - 1'b1;
        end else begin
            cnt  <= CW'(DIV - 1);
            bitn <= bitn + 1'b1;
            if (bitn == 0) begin
                if (r) busy <= 1'b0;  // glitch, not a start bit
            end else if (bitn <= 8) begin
                sh <= {r, sh[7:1]};
            end else begin
                busy <= 1'b0;
                if (r) begin  // good stop bit
                    data  <= sh;
                    valid <= 1'b1;
                end
            end
        end
    end
endmodule

module uart_tx #(
    parameter int DIV = 10
)(
    input  wire        clk,
    input  wire        rst,
    input  wire  [7:0] data,
    input  wire        start,  // ignored while busy
    output logic       tx,
    output logic       busy
);
    localparam int CW = $clog2(DIV + 1);

    logic [9:0]    sh;
    logic [3:0]    n;
    logic [CW-1:0] cnt;

    always_ff @(posedge clk) begin
        if (rst) begin
            tx   <= 1'b1;
            busy <= 1'b0;
            n    <= '0;
            cnt  <= '0;
        end else if (!busy) begin
            if (start) begin
                sh   <= {1'b1, data, 1'b0};
                busy <= 1'b1;
                n    <= '0;
                cnt  <= '0;
            end
        end else if (cnt != 0) begin
            cnt <= cnt - 1'b1;
        end else if (n == 4'd10) begin
            busy <= 1'b0;
        end else begin
            tx  <= sh[0];
            sh  <= {1'b1, sh[9:1]};
            n   <= n + 1'b1;
            cnt <= CW'(DIV - 1);
        end
    end
endmodule

`default_nettype wire
