// Behavioural async cellular RAM (address/data multiplexed with ADV#).
module psram_model (
    input wire [21:16] a, inout wire [15:0] dq, input wire adv_n, input wire ce0_n,
    input wire oe_n, input wire we_n, input wire ub_n, input wire lb_n);
    reg [15:0] mem [0:(1<<22)-1];
    reg [21:0] addr;
    reg [15:0] wd; reg wub, wlb, armed = 0;
    always @(negedge adv_n) if (!ce0_n) addr = {a, dq};
    always @(posedge adv_n) if (!ce0_n) addr = {a, dq};
    assign #5 dq = (!ce0_n && !oe_n && we_n) ? mem[addr] : 16'hzzzz;
    always @(dq or we_n or ce0_n or adv_n)
        if (!we_n && !ce0_n && adv_n) begin wd = dq; wub = ub_n; wlb = lb_n; armed = 1; end
    always @(posedge we_n) if (armed) begin
        if (!wlb) mem[addr][7:0]  = wd[7:0];
        if (!wub) mem[addr][15:8] = wd[15:8];
        armed = 0;
    end
endmodule
