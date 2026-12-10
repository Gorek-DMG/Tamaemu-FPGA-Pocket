// PN512 host-side model without RF, after tamaemu/src/pn512.c (GPL-3.0).
//
// The 4U / 4U+ firmware talks to an NXP PN512 over the B10 UART. Without a
// reader that answers, the firmware stalls at boot, so this model reproduces
// the register file, FIFO, a few commands and the byte protocol:
//   write: addr byte (bit7=0) then data byte, ack = the address echoed
//   read : addr|0x80, reply = register value
// There is no antenna: transmitted frames go nowhere and nothing is received.

`default_nettype none

module pn512_lite (
    input  wire       clk,
    input  wire       rst,
    input  wire       host_wr,      // one byte written by the firmware
    input  wire [7:0] host_byte,
    output wire       rep_valid,    // a reply byte is waiting
    output wire [7:0] rep_byte,
    input  wire       rep_pop,
    // savestate: register file and the half-done write
    output wire [518:0] ss_out,
    input  wire       ss_wr,
    input  wire [5:0] ss_widx,
    input  wire [15:0] ss_wdata
);

localparam R_COMMAND=6'h01, R_COMIRQ=6'h04, R_DIVIRQ=6'h05, R_ERROR=6'h06,
           R_STATUS1=6'h07, R_STATUS2=6'h08, R_FIFODATA=6'h09, R_FIFOLEVEL=6'h0A,
           R_CONTROL=6'h0C, R_BITFRAME=6'h0D, R_MODE=6'h11, R_TXCONTROL=6'h14,
           R_CRCMSB=6'h21, R_CRCLSB=6'h22, R_VERSION=6'h37;

reg [511:0] regs_q;
wire [7:0] regs [0:63];
genvar g;
generate for (g = 0; g < 64; g = g + 1) begin : v_regs assign regs[g] = regs_q[g*8 +: 8]; end endgenerate
reg [7:0] fifo [0:63];
reg [5:0] f_rd;
reg [6:0] f_n;
reg [7:0] buf25 [0:24];
reg [7:0] txq [0:63];
reg [5:0] q_r, q_w;
reg [6:0] q_n;
reg       wr_pending;
reg [5:0] wr_addr;
reg [31:0] prng;

assign ss_out = {wr_pending, wr_addr, regs_q};
assign rep_valid = (q_n != 0);
assign rep_byte  = txq[q_r];

// byte-processing FSM
localparam P_IDLE=4'd0, P_RESET=4'd1, P_MEMPUSH=4'd2, P_MEMPOP=4'd3, P_RANDID=4'd4,
           P_CRC=4'd5, P_CRCBIT=4'd6, P_WRNFCID=4'd7;
reg [3:0]  pst;
reg [5:0]  pcnt;
reg [15:0] crc;
reg [7:0]  crc_ch;
reg [7:0]  lcmd;
reg [7:0]  ack_byte;

wire [5:0] f_wr = f_rd + f_n[5:0];

task automatic push_reply; input [7:0] b;
    begin txq[q_w] <= b; q_w <= q_w + 1'b1; end
endtask

integer i;
reg [527:0] ss_tmp;

wire [31:0] prng1 = prng ^ (prng << 13);
wire [31:0] prng2 = prng1 ^ (prng1 >> 17);
wire [31:0] prng3 = prng2 ^ (prng2 << 5);

always @(posedge clk) begin : main
    reg do_push, do_pop;
    do_push = 1'b0; do_pop = rep_pop && (q_n != 0);
    if (do_pop) q_r <= q_r + 1'b1;

    if (rst) begin
        q_r <= 0; q_w <= 0; q_n <= 0;
        wr_pending <= 0;
        prng <= 32'h4E464331;
        pst <= P_RESET; pcnt <= 0;
        f_rd <= 0; f_n <= 0;
    end else begin
        case (pst)
        P_RESET: begin
            regs_q <= 512'd0
                | (512'h20 << (8*R_COMMAND)) | (512'h3F << (8*R_MODE)) | (512'h80 << (8*R_TXCONTROL))
                | (512'h40 << (8*6'h15)) | (512'h84 << (8*6'h18)) | (512'h4D << (8*6'h19))
                | (512'hEB << (8*6'h1F)) | (512'h48 << (8*6'h26)) | (512'h88 << (8*6'h27))
                | (512'h82 << (8*R_VERSION));
            f_n <= 0; f_rd <= 0;
            pst <= P_IDLE;
        end

        P_IDLE: if (host_wr) begin
            if (wr_pending) begin
                wr_pending <= 1'b0;
                do_push = 1'b1; ack_byte <= {2'b00, wr_addr};
                push_reply({2'b00, wr_addr});
                case (wr_addr)
                    R_COMMAND: begin
                        lcmd <= ((host_byte[3:0] == 4'h7) ? {4'h0, regs[R_COMMAND][3:0]} : {4'h0, host_byte[3:0]});
                        case ((host_byte[3:0] == 4'h7) ? regs[R_COMMAND][3:0] : host_byte[3:0])
                            4'h1: begin // MEM
                                pcnt <= 0;
                                pst <= (f_n == 0) ? P_MEMPUSH : P_MEMPOP;
                                regs_q[(R_COMMAND)*8 +: 8] <= {2'b00, host_byte[5:4], 4'h0};
                            end
                            4'h2: begin // RANDOMID
                                prng <= prng ^ 32'h1;
                                pcnt <= 0; pst <= P_RANDID;
                                regs_q[(R_COMMAND)*8 +: 8] <= {2'b00, host_byte[5:4], 4'h0};
                            end
                            4'h3: begin // CALCCRC
                                case (regs[R_MODE][1:0])
                                    2'd0: crc <= 16'h0000;
                                    2'd1: crc <= 16'h6363;
                                    2'd2: crc <= 16'hA671;
                                    default: crc <= 16'hFFFF;
                                endcase
                                pst <= P_CRC;
                                regs_q[(R_COMMAND)*8 +: 8] <= {2'b00, host_byte[5:4], 4'h3};
                            end
                            4'h4: begin // TRANSMIT: no antenna, frame is dropped
                                f_n <= 0;
                                regs_q[(R_COMIRQ)*8 +: 8] <= regs[R_COMIRQ] | 8'h50; // TX + IDLE
                                regs_q[(R_COMMAND)*8 +: 8] <= {2'b00, host_byte[5:4], 4'h0};
                            end
                            4'hF: pst <= P_RESET;
                            default: regs_q[(R_COMMAND)*8 +: 8] <= {2'b00, host_byte[5:4],
                                         ((host_byte[3:0] == 4'h7) ? regs[R_COMMAND][3:0] : host_byte[3:0])};
                        endcase
                    end
                    R_COMIRQ, R_DIVIRQ: begin
                        if (host_byte[7]) regs_q[(wr_addr)*8 +: 8] <= regs[wr_addr] | {1'b0, host_byte[6:0]};
                        else              regs_q[(wr_addr)*8 +: 8] <= regs[wr_addr] & ~{1'b0, host_byte[6:0]};
                    end
                    R_FIFODATA: begin
                        if (f_n < 7'd64) begin fifo[f_wr] <= host_byte; f_n <= f_n + 1'b1; end
                        else regs_q[(R_ERROR)*8 +: 8] <= regs[R_ERROR] | 8'h10;
                    end
                    R_FIFOLEVEL: if (host_byte[7]) begin
                        f_n <= 0; regs_q[(R_ERROR)*8 +: 8] <= regs[R_ERROR] & ~8'h10;
                    end
                    R_CONTROL: begin
                        if (host_byte[6]) regs_q[(R_COMIRQ)*8 +: 8] <= regs[R_COMIRQ] | 8'h01;
                        regs_q[(R_CONTROL)*8 +: 8] <= {3'b000, host_byte[4:0]};
                        if (host_byte[5]) begin pcnt <= 0; pst <= P_WRNFCID; end
                    end
                    R_BITFRAME: begin
                        regs_q[(R_BITFRAME)*8 +: 8] <= {1'b0, host_byte[6:0]};
                        if (host_byte[7] && regs[R_COMMAND][3:0] == 4'hC) begin
                            f_n <= 0;   // frame leaves (or is held) - either way FIFO empties
                            if (regs[R_TXCONTROL][1:0] != 0) regs_q[(R_COMIRQ)*8 +: 8] <= regs[R_COMIRQ] | 8'h40;
                        end
                    end
                    R_ERROR, R_STATUS1, R_STATUS2: ;
                    default: regs_q[(wr_addr)*8 +: 8] <= host_byte;
                endcase
            end else if (host_byte[7]) begin
                do_push = 1'b1;
                case (host_byte[5:0])
                    R_FIFODATA: begin
                        push_reply((f_n != 0) ? fifo[f_rd] : 8'h00);
                        if (f_n != 0) begin f_rd <= f_rd + 1'b1; f_n <= f_n - 1'b1; end
                    end
                    R_FIFOLEVEL: push_reply({1'b0, f_n});
                    R_STATUS1:   push_reply(8'h20 | (((regs[R_CRCMSB] == 0) && (regs[R_CRCLSB] == 0)) ? 8'h40 : 8'h00));
                    R_STATUS2:   push_reply((regs[R_COMMAND][3:0] == 4'hC || regs[R_COMMAND][3:0] == 4'h8) ? 8'h05 : 8'h00);
                    default:     push_reply(regs[host_byte[5:0]]);
                endcase
            end else begin
                wr_pending <= 1'b1;
                wr_addr <= host_byte[5:0];
            end
        end

        P_MEMPUSH: begin   // FIFO empty: buffer -> FIFO
            if (f_n < 7'd64) begin fifo[f_wr] <= buf25[pcnt]; f_n <= f_n + 1'b1; end
            if (pcnt == 6'd24) pst <= P_IDLE; else pcnt <= pcnt + 1'b1;
        end
        P_MEMPOP: begin    // FIFO -> buffer
            if (f_n != 0) begin
                buf25[pcnt] <= fifo[f_rd]; f_rd <= f_rd + 1'b1; f_n <= f_n - 1'b1;
            end
            if (pcnt == 6'd24 || f_n <= 7'd1) pst <= P_IDLE; else pcnt <= pcnt + 1'b1;
        end
        P_RANDID: begin
            prng <= prng3;
            buf25[pcnt] <= prng3[7:0];
            if (pcnt == 6'd9) pst <= P_IDLE; else pcnt <= pcnt + 1'b1;
        end
        P_WRNFCID: begin
            if (f_n < 7'd64) begin fifo[f_wr] <= buf25[pcnt]; f_n <= f_n + 1'b1; end
            if (pcnt == 6'd9) pst <= P_IDLE; else pcnt <= pcnt + 1'b1;
        end
        P_CRC: begin
            if (f_n == 0) begin
                regs_q[(R_CRCMSB)*8 +: 8] <= crc[15:8];
                regs_q[(R_CRCLSB)*8 +: 8] <= crc[7:0];
                regs_q[(R_DIVIRQ)*8 +: 8] <= regs[R_DIVIRQ] | 8'h04;
                pst <= P_IDLE;
            end else begin
                // ch = p ^ crc; ch ^= ch << 4; crc = (crc>>8) ^ (ch<<8) ^ (ch<<3) ^ (ch>>4)
                crc_ch <= (fifo[f_rd] ^ crc[7:0]) ^ ((fifo[f_rd] ^ crc[7:0]) << 4);
                f_rd <= f_rd + 1'b1; f_n <= f_n - 1'b1;
                pst <= P_CRCBIT;
            end
        end
        P_CRCBIT: begin
            crc <= (crc >> 8) ^ {crc_ch, 8'h00} ^ {5'd0, crc_ch, 3'd0} ^ {12'd0, crc_ch[7:4]};
            pst <= P_CRC;
        end
        default: pst <= P_IDLE;
        endcase

        if (ss_wr) begin
            ss_tmp = {9'd0, ss_out};
            ss_tmp[ss_widx*16 +: 16] = ss_wdata;
            regs_q <= ss_tmp[511:0]; wr_addr <= ss_tmp[517:512]; wr_pending <= ss_tmp[518];
            f_n <= 0; f_rd <= 0; q_r <= 0; q_w <= 0; pst <= P_IDLE;
        end

        // queue occupancy
        case ({do_push, do_pop})
            2'b10: q_n <= (q_n == 7'd64) ? q_n : q_n + 1'b1;
            2'b01: q_n <= q_n - 1'b1;
            default: ;
        endcase
        if (ss_wr) q_n <= 0;
    end
end

endmodule

`default_nettype wire
