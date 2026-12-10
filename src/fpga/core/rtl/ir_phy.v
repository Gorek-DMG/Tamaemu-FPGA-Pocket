// Infrared physical layer for the Pocket's IR transceiver (experimental).
//
// UART models (P's, iD L, iD, iD Melody): the "IR block" at 0x300B10 is serial
// interface Ch.1 of the S1C33E07. B13 is its control register (bit 7 TX enable,
// bit 6 RX enable) and B14 its IrDA register (bits 1:0 = 10 selects IrDA 1.0,
// bit 4 = 0 gives 3/16-bit pulses). The P's firmware programs B13=C3, B14=6A,
// B16=04 for device-to-device play: IrDA SIR at 115200 baud, 8N1, one 3/16-bit
// light pulse per 0 bit and darkness for 1 bits. There is no carrier.
//
// GPIO models (Plus Color, Hexagontchi): the firmware toggles the carrier on
// P03 itself and reads an active-low envelope on P05, so the LED follows P03
// and P05 is pulled low while light pulses keep arriving.
//
// Every edge seen on the receiver, every LED edge and every firmware write to
// the IR registers is logged with a timestamp, so a failed attempt with a
// real toy can be analysed from the .irlog file.

`default_nettype none

module ir_phy #(
    parameter integer SYS_HZ = 48000000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        enable,
    input  wire        gpio_mode,

    // UART side (from the SoC)
    input  wire        tx_strobe,
    input  wire [7:0]  tx_byte,
    input  wire [19:0] baud_div,       // B16/B17 divisor; baud = 576000 / (div + 1)
    input  wire        tx_en,          // B13 bit 7
    input  wire        rx_en,          // B13 bit 6
    input  wire        irda_mode,      // B14 bits 1:0 == 2'b10
    output reg         rx_valid,       // pulse
    output reg  [7:0]  rx_byte,

    // GPIO side
    input  wire        gpio_tx,        // P03
    output wire        gpio_rx_mark,   // 1 = carrier present (P05 reads low)

    // logging of firmware register writes
    input  wire        fw_wr,
    input  wire [3:0]  fw_reg,         // 0..7 = B10..B17, 8 = P0 port
    input  wire [7:0]  fw_data,
    input  wire        log_clear,

    // pins
    input  wire        ir_rx_pin,      // asynchronous
    output reg         ir_tx_led,

    // log read port (clk_log domain)
    input  wire        clk_log,
    input  wire [13:0] log_addr,
    output reg  [31:0] log_q
);

// ---------------------------------------------------------------- timing
// bit time in clk cycles: SYS_HZ * (div+1) / 576000  ~= (div+1) * 83.3 at 48 MHz
localparam integer CYC_PER_576K_X16 = (SYS_HZ * 16) / 576000;   // 16x oversampled
wire [31:0] bit_cyc = (({12'd0, baud_div} + 32'd1) * CYC_PER_576K_X16) >> 4;
wire [31:0] pulse_cyc = (bit_cyc * 3) >> 4;                       // 3/16 bit

// ---------------------------------------------------------------- receiver pin: sync + idle level
reg [2:0] rx_s;
always @(posedge clk) rx_s <= {rx_s[1:0], ir_rx_pin};
wire rx_raw = rx_s[2];
// the idle level is whatever the pin has held for 4 ms; light = the other level
reg        idle_lvl = 1'b1;
reg [23:0] stable_cnt;
always @(posedge clk) begin
    if (rx_raw != idle_lvl) begin
        if (stable_cnt == SYS_HZ / 250) idle_lvl <= rx_raw;
        else stable_cnt <= stable_cnt + 1'b1;
    end else stable_cnt <= 0;
end
wire light = enable && (rx_raw != idle_lvl);
reg  light_d;
always @(posedge clk) light_d <= light;
wire light_rise = light && !light_d;

// ---------------------------------------------------------------- GPIO envelope (150 us stretch)
localparam integer STRETCH = SYS_HZ / 6666;
reg [15:0] mark_cnt;
always @(posedge clk) begin
    if (light) mark_cnt <= STRETCH[15:0];
    else if (mark_cnt != 0) mark_cnt <= mark_cnt - 1'b1;
end
assign gpio_rx_mark = enable && gpio_mode && (mark_cnt != 0);

// ---------------------------------------------------------------- IrDA SIR transmitter
reg [9:0]  tx_sh;        // {stop, data[7:0], start}
reg [3:0]  tx_bits;
reg [31:0] tx_cnt;
reg        tx_busy;
reg        tx_led_irda;
always @(posedge clk) begin
    if (rst || !enable || gpio_mode) begin
        tx_busy <= 1'b0; tx_led_irda <= 1'b0;
    end else if (tx_strobe && !tx_busy && tx_en && irda_mode) begin
        tx_sh <= {1'b1, tx_byte, 1'b0};
        tx_bits <= 4'd10; tx_cnt <= 32'd0; tx_busy <= 1'b1;
    end else if (tx_busy) begin
        tx_led_irda <= !tx_sh[0] && (tx_cnt < pulse_cyc);
        if (tx_cnt + 1 >= bit_cyc) begin
            tx_cnt <= 32'd0;
            tx_sh <= {1'b1, tx_sh[9:1]};
            if (tx_bits == 4'd1) begin tx_busy <= 1'b0; tx_led_irda <= 1'b0; end
            tx_bits <= tx_bits - 1'b1;
        end else tx_cnt <= tx_cnt + 1'b1;
    end
end

always @(posedge clk)
    ir_tx_led <= enable && (gpio_mode ? gpio_tx : tx_led_irda);

// ---------------------------------------------------------------- IrDA SIR receiver
// A light pulse marks a 0 bit; the first pulse after idle is the start bit.
// The receiver ignores light while our own LED is on and for one bit time
// after each of our pulses (receiver recovery), so the firmware never hears its
// own echo. The far side cannot start answering before our stop bit, so a
// fast reply is never cut off.
// Each bit counts as 0 if a pulse starts in its window or light is still
// present a quarter bit in, which also copes with a slow receiver that
// stretches the 1.6 us pulses (tolerates up to ~10 us at 115200 baud).
reg [31:0] guard_cnt;
always @(posedge clk) begin
    if (ir_tx_led) guard_cnt <= bit_cyc;
    else if (guard_cnt != 0) guard_cnt <= guard_cnt - 1'b1;
end
wire rx_blank = ir_tx_led || (guard_cnt != 0);
wire rx_on    = enable && !gpio_mode && rx_en && irda_mode;

reg [31:0] rx_cnt;
reg [3:0]  rx_bit;       // 0 = idle, 1..8 data, 9 stop
reg        rx_seen;      // pulse seen in the current bit window
reg [7:0]  rx_sh;
always @(posedge clk) begin
    rx_valid <= 1'b0;
    if (rst || !rx_on) begin
        rx_bit <= 0;
    end else if (rx_bit == 0) begin
        if (light_rise && !rx_blank) begin rx_bit <= 4'd1; rx_cnt <= 32'd0; rx_seen <= 1'b0; end
    end else begin
        // window k spans [k-1/2, k+1/2) bit times after the start pulse
        if ((light_rise && rx_cnt >= (bit_cyc >> 1)) ||
            (light && rx_cnt == bit_cyc + (bit_cyc >> 2)))
            rx_seen <= 1'b1;
        if (rx_cnt + 1 >= bit_cyc + (bit_cyc >> 1)) begin
            rx_cnt <= rx_cnt + 1 - bit_cyc;
            if (rx_bit == 4'd9) begin
                rx_bit <= 0;
                if (!rx_seen) begin rx_valid <= 1'b1; rx_byte <= rx_sh; end   // stop bit must be dark
            end else begin
                rx_sh <= {!rx_seen, rx_sh[7:1]};
                rx_bit <= rx_bit + 1'b1;
            end
            rx_seen <= 1'b0;
        end else rx_cnt <= rx_cnt + 1'b1;
        if (rx_blank) rx_bit <= 0;      // our own transmission started: drop the frame
    end
end

// ---------------------------------------------------------------- event log
// entry: {type[3:0], payload[11:0], dt[15:0]}; dt in ~1 us units (SYS_HZ/1e6 cycles)
//   1 rx level, 2 led level, 3 fw write {reg[3:0], data}, 5 rx byte decoded, F time overflow
localparam integer US_DIV = SYS_HZ / 1000000;
reg [31:0] logm [0:16383];
reg [13:0] wptr;
reg        full;
reg [7:0]  us_div;
reg [31:0] dt_us;
reg        rx_lvl_d, led_d;
reg        ev_we;
reg [31:0] ev_data;

always @(posedge clk) begin
    ev_we <= 1'b0;
    if (us_div == US_DIV - 1) begin us_div <= 0; dt_us <= dt_us + 1'b1; end else us_div <= us_div + 1'b1;
    rx_lvl_d <= rx_raw;
    led_d <= ir_tx_led;
    if (log_clear) begin
        wptr <= 0; full <= 1'b0; dt_us <= 0;
    end else if (enable && !full) begin
        // one event per cycle, in priority order; the rest waits a cycle
        if (dt_us > 32'h0000FFFF) begin
            ev_we <= 1'b1; ev_data <= {4'hF, dt_us[27:16], 16'hFFFF}; dt_us <= dt_us - 32'h0000FFFF;
        end else if (rx_raw != rx_lvl_d) begin
            ev_we <= 1'b1; ev_data <= {4'h1, 11'd0, rx_raw, dt_us[15:0]}; dt_us <= 0;
        end else if (ir_tx_led != led_d) begin
            ev_we <= 1'b1; ev_data <= {4'h2, 11'd0, ir_tx_led, dt_us[15:0]}; dt_us <= 0;
        end else if (fw_wr) begin
            ev_we <= 1'b1; ev_data <= {4'h3, fw_reg, fw_data, dt_us[15:0]}; dt_us <= 0;
        end else if (rx_valid) begin
            ev_we <= 1'b1; ev_data <= {4'h5, 4'd0, rx_byte, dt_us[15:0]}; dt_us <= 0;
        end
    end
    if (ev_we) begin
        if (wptr == 14'h3FFF) full <= 1'b1; else wptr <= wptr + 1'b1;
    end
end
always @(posedge clk) if (ev_we && !full) logm[wptr] <= ev_data;

// plain synchronous read (so it maps to block RAM), then mask entries past the end
reg [13:0] wptr_l1, wptr_l2;
reg        full_l1, full_l2;
reg [31:0] log_raw;
reg [13:0] log_addr_d;
always @(posedge clk_log) log_raw <= logm[log_addr];
always @(posedge clk_log) begin
    wptr_l1 <= wptr; wptr_l2 <= wptr_l1; full_l1 <= full; full_l2 <= full_l1;
    log_addr_d <= log_addr;
    log_q <= (full_l2 || log_addr_d < wptr_l2) ? log_raw : 32'd0;
end

endmodule

`default_nettype wire
