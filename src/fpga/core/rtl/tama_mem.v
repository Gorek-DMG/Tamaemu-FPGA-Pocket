// External memory for the NOR image (cellular RAM 0 on the Pocket).
//
//  * APF bridge writes to 0x00000000-0x007FFFFF (ROM + save slots) go through
//    an async FIFO into PSRAM.
//  * APF bridge reads of the same range (save unload) are forwarded to the
//    clk_sys side and answered before the next read strobe.
//  * The SoC's flash/ROM port shares the PSRAM; the bridge has priority.
//
// The bridge is big-endian (bridge_endian_little = 0): file byte 0 is in
// bits [31:24]. The SoC sees little-endian halfwords.

`default_nettype none

module tama_mem #(parameter real SYS_MHZ = 48.0) (
    // APF bridge, clk_74a domain
    input  wire        clk_74a,
    input  wire [31:0] bridge_addr,
    input  wire        bridge_wr,
    input  wire [31:0] bridge_wr_data,
    input  wire        bridge_rd,
    output reg  [31:0] bridge_rd_data,

    // system side
    input  wire        clk_sys,
    input  wire        soc_req,
    input  wire        soc_we,
    input  wire [21:0] soc_addr,
    input  wire        soc_bank,
    input  wire [15:0] soc_wdata,
    output reg         soc_ack,
    output reg  [15:0] soc_rdata,

    // PSRAM pins
    output wire [21:16] cram_a,
    inout  wire [15:0]  cram_dq,
    input  wire         cram_wait,
    output wire         cram_clk,
    output wire         cram_adv_n,
    output wire         cram_cre,
    output wire         cram_ce0_n,
    output wire         cram_ce1_n,
    output wire         cram_oe_n,
    output wire         cram_we_n,
    output wire         cram_ub_n,
    output wire         cram_lb_n
);

// ------------------------------------------------------------ clk_74a side
wire in_range = (bridge_addr[31:24] == 8'd0);   // bank 0: NOR image, bank 1: savestate blob

wire        fifo_full;
wire        fifo_empty;
wire [53:0] fifo_dout;
reg         fifo_rd = 1'b0;
async_fifo #(.W(54), .AW(4)) wfifo (
    .wclk(clk_74a), .wr(bridge_wr && in_range), .din({bridge_addr[23:2], bridge_wr_data}), .full(fifo_full),
    .rclk(clk_sys), .rd(fifo_rd), .dout(fifo_dout), .empty(fifo_empty)
);

reg        rq_tog = 0;
reg [21:0] rq_addr;
reg [31:0] rs_data;          // written in clk_sys domain before rs_tog flips
reg        rs_tog = 0;
reg [2:0]  rs_tog_s = 0;
always @(posedge clk_74a) begin
    if (bridge_rd && in_range) begin
        rq_addr <= bridge_addr[23:2];
        rq_tog  <= ~rq_tog;
    end
    rs_tog_s <= {rs_tog_s[1:0], rs_tog};
    if (rs_tog_s[2] != rs_tog_s[1]) bridge_rd_data <= rs_data;
end

// ------------------------------------------------------------ clk_sys side
reg [2:0]  rq_tog_s = 0;
reg        rd_pending = 0;
always @(posedge clk_sys) rq_tog_s <= {rq_tog_s[1:0], rq_tog};

reg         p_wen, p_ren, p_hi, p_lo, p_bank;
reg  [21:0] p_addr;
reg  [15:0] p_wdata;
wire        p_busy, p_avail;
wire [15:0] p_rdata;

psram #(.CLOCK_SPEED(SYS_MHZ)) ram (
    .clk(clk_sys), .bank_sel(p_bank), .addr(p_addr),
    .write_en(p_wen), .data_in(p_wdata), .write_high_byte(p_hi), .write_low_byte(p_lo),
    .read_en(p_ren), .read_avail(p_avail), .data_out(p_rdata), .busy(p_busy),
    .cram_a(cram_a), .cram_dq(cram_dq), .cram_wait(cram_wait), .cram_clk(cram_clk),
    .cram_adv_n(cram_adv_n), .cram_cre(cram_cre), .cram_ce0_n(cram_ce0_n), .cram_ce1_n(cram_ce1_n),
    .cram_oe_n(cram_oe_n), .cram_we_n(cram_we_n), .cram_ub_n(cram_ub_n), .cram_lb_n(cram_lb_n)
);

localparam J_IDLE=3'd0, J_GO=3'd1, J_WAIT0=3'd2, J_WAIT=3'd3;
localparam K_LOAD=2'd0, K_UNLOAD=2'd1, K_SOC=2'd2;
reg [2:0]  js;
reg [1:0]  kind;
reg        half;          // 0 = first halfword, 1 = second
reg [53:0] job;
reg [21:0] ul_addr;
reg [15:0] ul_hw0;

always @(posedge clk_sys) begin
    p_wen <= 1'b0; p_ren <= 1'b0; fifo_rd <= 1'b0; soc_ack <= 1'b0;
    if (rq_tog_s[2] != rq_tog_s[1]) begin rd_pending <= 1'b1; ul_addr <= rq_addr; end

    case (js)
    J_IDLE: begin
        half <= 1'b0;
        if (!fifo_empty && !fifo_rd) begin
            job <= fifo_dout; fifo_rd <= 1'b1; kind <= K_LOAD; js <= J_GO;
        end else if (rd_pending) begin
            rd_pending <= 1'b0; kind <= K_UNLOAD; js <= J_GO;
        end else if (soc_req && !soc_ack) begin
            kind <= K_SOC; js <= J_GO;
        end
    end
    J_GO: if (!p_busy) begin
        p_hi <= 1'b1; p_lo <= 1'b1;
        case (kind)
            K_LOAD: begin
                p_addr  <= {job[52:32], half}; p_bank <= job[53];
                p_wdata <= half ? {job[7:0], job[15:8]} : {job[23:16], job[31:24]};
                p_wen   <= 1'b1;
            end
            K_UNLOAD: begin p_addr <= {ul_addr[20:0], half}; p_bank <= ul_addr[21]; p_ren <= 1'b1; end
            default: begin
                p_addr <= soc_addr; p_wdata <= soc_wdata; p_bank <= soc_bank;
                if (soc_we) p_wen <= 1'b1; else p_ren <= 1'b1;
            end
        endcase
        js <= J_WAIT0;
    end
    J_WAIT0: js <= J_WAIT;          // busy is visible from this cycle
    J_WAIT: if (!p_busy) begin
        case (kind)
            K_LOAD: if (!half) begin half <= 1'b1; js <= J_GO; end else js <= J_IDLE;
            K_UNLOAD: if (!half) begin ul_hw0 <= p_rdata; half <= 1'b1; js <= J_GO; end
                      else begin
                          rs_data <= {ul_hw0[7:0], ul_hw0[15:8], p_rdata[7:0], p_rdata[15:8]};
                          rs_tog  <= ~rs_tog;
                          js <= J_IDLE;
                      end
            default: begin soc_rdata <= p_rdata; soc_ack <= 1'b1; js <= J_IDLE; end
        endcase
    end
    default: js <= J_IDLE;
    endcase
end

initial js = J_IDLE;

endmodule

`default_nettype wire
