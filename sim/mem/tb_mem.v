`timescale 1ns/1ps
module tb;
    reg clk74 = 0, clks = 0;
    always #6.734 clk74 = ~clk74;     // 74.25 MHz
    always #10.4167 clks = ~clks;     // 48 MHz
    reg [31:0] baddr = 0, bwdata = 0; reg bwr = 0, brd = 0; wire [31:0] brdata;
    reg soc_req = 0, soc_we = 0; reg [21:0] soc_addr = 0; reg [15:0] soc_wdata = 0;
    wire soc_ack; wire [15:0] soc_rdata;
    wire [21:16] ca; wire [15:0] cdq; wire cclk, adv, cre, ce0, ce1, oe, we, ub, lb;
    tama_mem #(.SYS_MHZ(48.0)) dut(.clk_74a(clk74), .bridge_addr(baddr), .bridge_wr(bwr), .bridge_wr_data(bwdata),
        .bridge_rd(brd), .bridge_rd_data(brdata), .clk_sys(clks), .soc_req(soc_req), .soc_we(soc_we),
        .soc_addr(soc_addr), .soc_bank(1'b0), .soc_wdata(soc_wdata), .soc_ack(soc_ack), .soc_rdata(soc_rdata),
        .cram_a(ca), .cram_dq(cdq), .cram_wait(1'b0), .cram_clk(cclk), .cram_adv_n(adv), .cram_cre(cre),
        .cram_ce0_n(ce0), .cram_ce1_n(ce1), .cram_oe_n(oe), .cram_we_n(we), .cram_ub_n(ub), .cram_lb_n(lb));
    psram_model chip(.a(ca), .dq(cdq), .adv_n(adv), .ce0_n(ce0), .oe_n(oe), .we_n(we), .ub_n(ub), .lb_n(lb));
    psram_model chip1(.a(ca), .dq(cdq), .adv_n(adv), .ce0_n(ce1), .oe_n(oe), .we_n(we), .ub_n(ub), .lb_n(lb));
    integer i, errs = 0; reg [31:0] pv;
    function [31:0] pat(input integer i); pat = i * 32'h9E3779B1 ^ 32'h12345678; endfunction
    initial begin
        #200;
        // bridge load: 256 words, as fast as the bridge can (one every 4 clk_74a cycles)
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk74); baddr <= i*4; bwdata <= pat(i); bwr <= 1;
            @(posedge clk74); bwr <= 0;
            repeat (30) @(posedge clk74);
        end
        repeat (2000) @(posedge clk74);
        // SoC reads halfwords: byte 0 of the file must be the low byte of halfword 0
        for (i = 0; i < 16; i = i + 1) begin
            @(posedge clks); soc_addr <= i; soc_req <= 1; soc_we <= 0;
            @(posedge clks); while (!soc_ack) @(posedge clks);
            soc_req <= 0;
            pv = pat(i/2);
            if (soc_rdata !== ((i & 1) ? {pv[7:0], pv[15:8]} : {pv[23:16], pv[31:24]})) begin
                $display("SOC RD mismatch hw %0d: %h", i, soc_rdata); errs = errs + 1; end
            @(posedge clks);
        end
        // SoC writes halfword 3 (bytes 6,7 of the file)
        @(posedge clks); soc_addr <= 3; soc_wdata <= 16'hBEEF; soc_we <= 1; soc_req <= 1;
        @(posedge clks); while (!soc_ack) @(posedge clks); soc_req <= 0; soc_we <= 0;
        // bridge unload: read 256 words back, one strobe every ~40 clk_74a cycles, sample just before next strobe
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk74); baddr <= i*4; brd <= 1;
            @(posedge clk74); brd <= 0;
            repeat (40) @(posedge clk74);
            pv = pat(i);
            if (brdata !== ((i == 1) ? {pv[31:16], 16'hEFBE} : pv)) begin
                $display("UNLOAD mismatch word %0d: %h expected %h", i, brdata, pat(i)); errs = errs + 1; end
        end
        // savestate window (bank 1) through the bridge: write then read back
        for (i = 0; i < 8; i = i + 1) begin
            @(posedge clk74); baddr <= 32'h00800000 + i*4; bwdata <= ~pat(i); bwr <= 1;
            @(posedge clk74); bwr <= 0; repeat (30) @(posedge clk74);
        end
        repeat (500) @(posedge clk74);
        for (i = 0; i < 8; i = i + 1) begin
            @(posedge clk74); baddr <= 32'h00800000 + i*4; brd <= 1;
            @(posedge clk74); brd <= 0; repeat (40) @(posedge clk74);
            if (brdata !== ~pat(i)) begin $display("BANK1 mismatch %0d: %h", i, brdata); errs = errs + 1; end
        end
        if (chip.mem[0] !== 16'h3412) begin $display("bank 0 clobbered"); errs = errs + 1; end
        $display("tama_mem test done, errors=%0d", errs);
        $finish;
    end
endmodule
