// Two IR PHYs facing each other: A's LED lights B's receiver and vice versa.
// 'stretch' widens every light pulse B sees (slow receiver), 'echo' lets A see its own LED.
module ir_pair (
    input  wire clk, input wire rst, input wire log_clear,
    input  wire [19:0] baud_div,
    input  wire a_tx_en, input wire a_irda, input wire b_rx_en,
    input  wire a_strobe, input wire [7:0] a_byte,
    input  wire [15:0] stretch, input wire echo,
    output wire a_led, output wire b_valid, output wire [7:0] b_byte, output wire a_valid, output wire [7:0] a_byte_rx,
    input  wire [13:0] log_addr, output wire [31:0] a_log_q
);
    reg [15:0] st_cnt = 0;
    always @(posedge clk) if (a_led) st_cnt <= stretch; else if (st_cnt != 0) st_cnt <= st_cnt - 1'b1;
    wire b_light = a_led || (st_cnt != 0);
    wire b_led;
    ir_phy #(.SYS_HZ(48000000)) A (
        .clk(clk), .rst(rst), .enable(1'b1), .gpio_mode(1'b0),
        .tx_strobe(a_strobe), .tx_byte(a_byte), .baud_div(baud_div), .tx_en(a_tx_en), .rx_en(1'b1), .irda_mode(a_irda),
        .rx_valid(a_valid), .rx_byte(a_byte_rx), .gpio_tx(1'b0), .gpio_rx_mark(),
        .fw_wr(1'b0), .fw_reg(4'd0), .fw_data(8'd0), .log_clear(log_clear),
        .ir_rx_pin(!((echo && a_led) || b_led)), .ir_tx_led(a_led),
        .clk_log(clk), .log_addr(log_addr), .log_q(a_log_q));
    ir_phy #(.SYS_HZ(48000000)) B (
        .clk(clk), .rst(rst), .enable(1'b1), .gpio_mode(1'b0),
        .tx_strobe(1'b0), .tx_byte(8'd0), .baud_div(baud_div), .tx_en(1'b1), .rx_en(b_rx_en), .irda_mode(1'b1),
        .rx_valid(b_valid), .rx_byte(b_byte), .gpio_tx(1'b0), .gpio_rx_mark(),
        .fw_wr(1'b0), .fw_reg(4'd0), .fw_data(8'd0), .log_clear(1'b0),
        .ir_rx_pin(!b_light), .ir_tx_led(b_led),
        .clk_log(clk), .log_addr(14'd0), .log_q());
endmodule
