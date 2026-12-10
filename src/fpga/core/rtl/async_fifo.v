// Small dual-clock FIFO with Gray-coded pointers (first-word fall-through).
`default_nettype none
module async_fifo #(parameter W = 53, parameter AW = 4) (
    input  wire         wclk,
    input  wire         wr,
    input  wire [W-1:0] din,
    output wire         full,
    input  wire         rclk,
    input  wire         rd,
    output wire [W-1:0] dout,
    output wire         empty
);
reg [W-1:0] mem [0:(1<<AW)-1];
reg [AW:0] wbin = 0, wgray = 0, rbin = 0, rgray = 0;
reg [AW:0] rgray_w1 = 0, rgray_w2 = 0, wgray_r1 = 0, wgray_r2 = 0;

wire [AW:0] wbin_n  = wbin + {{AW{1'b0}}, (wr && !full)};
wire [AW:0] wgray_n = (wbin_n >> 1) ^ wbin_n;
assign full = (wgray == {~rgray_w2[AW:AW-1], rgray_w2[AW-2:0]});
always @(posedge wclk) begin
    if (wr && !full) mem[wbin[AW-1:0]] <= din;
    wbin <= wbin_n; wgray <= wgray_n;
    rgray_w1 <= rgray; rgray_w2 <= rgray_w1;
end

wire [AW:0] rbin_n  = rbin + {{AW{1'b0}}, (rd && !empty)};
wire [AW:0] rgray_n = (rbin_n >> 1) ^ rbin_n;
assign empty = (rgray == wgray_r2);
assign dout  = mem[rbin[AW-1:0]];
always @(posedge rclk) begin
    rbin <= rbin_n; rgray <= rgray_n;
    wgray_r1 <= wgray; wgray_r2 <= wgray_r1;
end
endmodule
`default_nettype wire
