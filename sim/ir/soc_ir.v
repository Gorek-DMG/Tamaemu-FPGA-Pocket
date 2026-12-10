// SoC + its IR PHY (wired as in core_top) facing a peer IR PHY driven by the testbench.
module soc_ir (
    input  wire clk, input wire rst,
    output wire        mem_req, output wire mem_we, output wire [21:0] mem_addr, output wire mem_bank,
    output wire [15:0] mem_wdata, input wire mem_ack, input wire [15:0] mem_rdata,
    input  wire        peer_strobe, input wire [7:0] peer_byte, output wire peer_valid, output wire [7:0] peer_rx,
    output wire        soc_led, output wire peer_led, output wire cpu_stopped, output wire [31:0] dbg_pc
);
    wire ir_tx_strobe, ir_tx_en, ir_rx_en, ir_irda_mode, ir_gpio_tx, ir_rx_valid, ir_gpio_mark, ir_fw_wr;
    wire [7:0] ir_tx_byte, ir_rx_byte, ir_fw_data; wire [19:0] ir_div; wire [3:0] ir_fw_reg;
    tama_soc #(.SYS_HZ(48000000)) soc (
        .clk(clk), .rst(rst), .model(3'd0), .stay_awake(1'b0), .rtc_mult(7'd1), .rtc_sync(1'b0),
        .rtc_date_bcd(32'd0), .rtc_time_bcd(32'd0), .buttons(3'd0), .tail_fill(1'b0), .file_size(24'd0), .tail_done(),
        .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_bank(mem_bank), .mem_wdata(mem_wdata),
        .mem_ack(mem_ack), .mem_rdata(mem_rdata),
        .clk_vid(clk), .vid_addr(14'd0), .vid_q(), .lcd_visible(), .lcd_inverted(), .lcd_bgr(), .piezo(),
        .ss_save_req(1'b0), .ss_load_req(1'b0), .ss_done(), .ss_fail(), .epoch_in(32'd0), .epoch_valid(1'b0),
        .catch_mult(7'd0), .catching_up(),
        .ir_tx_strobe(ir_tx_strobe), .ir_tx_byte(ir_tx_byte), .ir_div(ir_div), .ir_tx_en(ir_tx_en), .ir_rx_en(ir_rx_en),
        .ir_irda_mode(ir_irda_mode), .ir_gpio_tx(ir_gpio_tx), .ir_rx_valid(ir_rx_valid), .ir_rx_byte(ir_rx_byte),
        .ir_gpio_mark(ir_gpio_mark), .ir_fw_wr(ir_fw_wr), .ir_fw_reg(ir_fw_reg), .ir_fw_data(ir_fw_data),
        .cpu_stopped(cpu_stopped), .dbg_status(), .dbg_pc(dbg_pc));
    // optical channel: each receiver sees the other LED and its own (echo)
    ir_phy #(.SYS_HZ(48000000)) irp (
        .clk(clk), .rst(rst), .enable(!rst), .gpio_mode(1'b0),
        .tx_strobe(ir_tx_strobe), .tx_byte(ir_tx_byte), .baud_div(ir_div), .tx_en(ir_tx_en), .rx_en(ir_rx_en), .irda_mode(ir_irda_mode),
        .rx_valid(ir_rx_valid), .rx_byte(ir_rx_byte), .gpio_tx(ir_gpio_tx), .gpio_rx_mark(ir_gpio_mark),
        .fw_wr(ir_fw_wr), .fw_reg(ir_fw_reg), .fw_data(ir_fw_data), .log_clear(1'b0),
        .ir_rx_pin(!(peer_led || soc_led)), .ir_tx_led(soc_led), .clk_log(clk), .log_addr(14'd0), .log_q());
    ir_phy #(.SYS_HZ(48000000)) peer (
        .clk(clk), .rst(rst), .enable(1'b1), .gpio_mode(1'b0),
        .tx_strobe(peer_strobe), .tx_byte(peer_byte), .baud_div(20'd4), .tx_en(1'b1), .rx_en(1'b1), .irda_mode(1'b1),
        .rx_valid(peer_valid), .rx_byte(peer_rx), .gpio_tx(1'b0), .gpio_rx_mark(),
        .fw_wr(1'b0), .fw_reg(4'd0), .fw_data(8'd0), .log_clear(1'b0),
        .ir_rx_pin(!(soc_led || peer_led)), .ir_tx_led(peer_led), .clk_log(clk), .log_addr(14'd0), .log_q());
endmodule
