// Tamagotchi colour (S1C33E07) system-on-chip for the Analogue Pocket.
//
// Hardware port of tamaemu's mem.c / periph.c / lcd.c (GPL-3.0, maragotchi).
// Everything here runs in the clk_sys domain.
//
// Differences from tamaemu worth knowing:
//  * tamaemu counts one MCLK cycle per instruction. Here the CPU runs as fast
//    as it can and timers / RTC / slp auto-wake run on a real-time MCLK tick
//    derived from the crystal of the selected model and the CMU dividers.
//  * IR / NFC link play is not wired to anything. The PN512 of the 4U family
//    is modelled (no antenna) so the firmware boots.
//  * The NOR image (ROM + flash save) lives in PSRAM and is reached through a
//    16K-entry direct-mapped cache.

`default_nettype none

module tama_soc #(
    parameter integer SYS_HZ = 48000000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [2:0]  model,          // 0 P's 1 iD L 2 iD 3 iD Melody 4 4U+ 5 4U 6 Plus Color 7 Hexa
    input  wire        stay_awake,
    input  wire [6:0]  rtc_mult,       // game clock multiplier (1 = real time)
    input  wire        rtc_sync,       // preload RTC from Pocket at reset
    input  wire [31:0] rtc_date_bcd,
    input  wire [31:0] rtc_time_bcd,
    input  wire [2:0]  buttons,        // bit0 A, bit1 B, bit2 C (1 = pressed)
    // ROM files shorter than the NOR (e.g. 8 MiB - 2 KiB dumps): zero the rest
    // once after loading, like tamaemu's calloc'd buffer. Skipped when a .sav
    // (always the full NOR size) was loaded.
    input  wire        tail_fill,
    input  wire [23:0] file_size,
    output reg         tail_done,

    // NOR image in external memory (16-bit words)
    output reg         mem_req,
    output reg         mem_we,
    output reg  [21:0] mem_addr,
    output wire        mem_bank,       // 0 = NOR image, 1 = savestate blob
    output reg  [15:0] mem_wdata,
    input  wire        mem_ack,
    input  wire [15:0] mem_rdata,

    // framebuffer (128x128 RGB565) read port for video, clk_vid domain
    input  wire        clk_vid,
    input  wire [13:0] vid_addr,
    output reg  [15:0] vid_q,

    // savestates (blob in PSRAM bank 1) and catch-up after a wake
    input  wire        ss_save_req,    // pulse: freeze, dump, ss_done
    input  wire        ss_load_req,    // pulse: blob already written, restore, ss_done
    output reg         ss_done,        // pulse
    output reg         ss_fail,        // valid with ss_done: blob rejected
    input  wire [31:0] epoch_in,       // Pocket clock, seconds
    input  wire        epoch_valid,
    input  wire [6:0]  catch_mult,     // game clock speed while catching up (0 = off)
    output wire        catching_up,
    output wire        lcd_visible,
    output wire        lcd_inverted,
    output wire        lcd_bgr,

    // audio: piezo level (T0 PWM output), updated each cycle
    output wire        piezo,

    // infrared (see ir_phy.v)
    output reg         ir_tx_strobe,
    output reg  [7:0]  ir_tx_byte,
    output wire [19:0] ir_div,
    output wire        ir_tx_en,       // serial Ch.1 control B13: TX enable
    output wire        ir_rx_en,       //                          RX enable
    output wire        ir_irda_mode,   // serial Ch.1 IrDA register B14 = IrDA 1.0
    output wire        ir_gpio_tx,
    input  wire        ir_rx_valid,
    input  wire [7:0]  ir_rx_byte,
    input  wire        ir_gpio_mark,
    output reg         ir_fw_wr,
    output reg  [3:0]  ir_fw_reg,
    output reg  [7:0]  ir_fw_data,

    output wire        cpu_stopped,
    output wire [3:0]  dbg_status,     // {fb written, disp_on, sleep_out, cpu halted}
    output wire [31:0] dbg_pc
);

// =====================================================================
// model profile (tamaemu device.c)
// =====================================================================
wire        fam8    = (model == 3'd0 || model == 3'd1 || model == 3'd4 || model == 3'd5);
wire [31:0] rom_base   = fam8 ? 32'h02000000 : 32'h00C00000;
wire [31:0] rom_size   = fam8 ? 32'h00800000 : 32'h00400000;
wire [31:0] ttbr_reset = fam8 ? 32'h02400000 : 32'h00C00000;
reg  [31:0] osc3_hz;
reg  [15:0] sleep_flag;
always @(*) begin
    case (model)
        3'd0: begin osc3_hz = 32'd18432000; sleep_flag = 16'h146C; end
        3'd1: begin osc3_hz = 32'd18432000; sleep_flag = 16'h0FD8; end
        3'd2: begin osc3_hz = 32'd18432000; sleep_flag = 16'h0EFC; end
        3'd3: begin osc3_hz = 32'd18432000; sleep_flag = 16'h11E0; end
        3'd4: begin osc3_hz = 32'd30000000; sleep_flag = 16'h1440; end
        3'd5: begin osc3_hz = 32'd30000000; sleep_flag = 16'h1534; end
        3'd6: begin osc3_hz = 32'd20000000; sleep_flag = 16'h0368; end
        default: begin osc3_hz = 32'd20000000; sleep_flag = 16'h0000; end
    endcase
end
wire flash_top_boot   = (model == 3'd6 || model == 3'd7);
wire debug_strap_high = (model == 3'd6);
wire ir_gpio          = (model == 3'd6 || model == 3'd7);
wire nfc_pn512        = (model == 3'd4 || model == 3'd5);
wire wake_press_lost  = (model == 3'd4 || model == 3'd5);
wire force_awake      = stay_awake || (wake_press_lost && eff_mult > 7'd1);

// =====================================================================
// CPU
// =====================================================================
wire        cpu_req, cpu_we, cpu_ifetch;
wire [1:0]  cpu_size;
wire [31:0] cpu_addr, cpu_wdata;
reg         cpu_ack;        // registered acknowledge (slow paths)
reg  [31:0] cpu_rdata;
wire        cpu_ack_w;      // to the CPU: registered ack, or same-cycle ack of a fast read
wire        cpu_halted, cpu_retire;
reg         irq_any;
reg  [6:0]  irq_vec;
reg  [2:0]  irq_lvl;
reg         mclk_tick;
reg  [319:0] cmu_q;
wire [31:0]  cmu_word [0:9];
reg         cpu_hold;       // held while the cache is being cleared after reset
// The real core runs one instruction per MCLK at most. When the firmware drops
// MCLK to the 32 kHz crystal (4U low-power), the CPU must slow down with it.
reg  [3:0]  step_tokens = 4'd8;

// savestate plumbing: the register image is read word by word straight from the
// registers (CPU and peripherals are frozen meanwhile) and written back word by word
localparam integer SS_SOC_WORDS = 79;
localparam integer SS_CPU_W0    = 79;
localparam integer SS_NFC_W0    = 129;
localparam integer SS_WORDS     = 162;
wire          cpu_frozen;
wire [784:0]  cpu_ss_out;
wire [518:0]  nfc_ss_out;
wire [1263:0] ss_soc_img;
wire [SS_WORDS*16-1:0] ss_img = {9'd0, nfc_ss_out, 15'd0, cpu_ss_out, ss_soc_img};
reg  [1263:0] ss_tmp;
reg           ss_ld_we;
reg  [7:0]    ss_ld_idx;
reg  [15:0]   ss_ld_data;
reg           ss_active;
reg           ss_pend_save = 1'b0, ss_pend_load = 1'b0;
wire          ss_freeze = ss_pend_save | ss_pend_load | ss_active;
assign        mem_bank  = ss_active;

wire [27:0] if_addr;     // instruction port (combinational from the CPU)
wire        if_hit;
wire [15:0] if_data;

s1c33_cpu cpu (
    .clk(clk), .rst(rst | cpu_hold), .ttbr_reset(ttbr_reset),
    .bus_req(cpu_req), .bus_we(cpu_we), .bus_size(cpu_size), .bus_addr(cpu_addr),
    .bus_wdata(cpu_wdata), .bus_ifetch(cpu_ifetch), .bus_ack(cpu_ack_w), .bus_rdata(cpu_rdata),
    .if_addr(if_addr), .if_hit(if_hit), .if_data(if_data),
    .irq_pending(irq_any), .irq_vec(irq_vec), .irq_level(irq_lvl),
    .mclk_tick(mclk_tick), .step_en(step_tokens != 4'd0), .step_en2(step_tokens >= 4'd2), .cmu_opt_armed(cmu_word[5][13:9] != 5'd0),
    .ss_freeze(ss_freeze), .ss_frozen(cpu_frozen), .ss_out(cpu_ss_out),
    .ss_wr(ss_ld_we && ss_ld_idx >= SS_CPU_W0 && ss_ld_idx < SS_NFC_W0),
    .ss_widx(ss_ld_idx - SS_CPU_W0[7:0]), .ss_wdata(ss_ld_data),
    .halted(cpu_halted), .stopped(cpu_stopped), .retire(cpu_retire), .dbg_pc(dbg_pc)
);

// =====================================================================
// on-chip memories
// =====================================================================
// A0RAM 32 KiB, IVRAM 12 KiB (16 KiB array), DSTRAM 4 KiB. Split in byte lanes.
reg [7:0] a0_lo [0:16383]; reg [7:0] a0_hi [0:16383];
reg [7:0] iv_lo [0:8191];  reg [7:0] iv_hi [0:8191];
reg [7:0] ds_lo [0:2047];  reg [7:0] ds_hi [0:2047];
reg [7:0] io_ram [0:8191];

// ROM cache: {valid, tag[7:0], data[15:0]}
reg [24:0] cache [0:16383];
reg [24:0] cache_q;
reg [13:0] cache_raddr;
wire [13:0] cache_ra_c;
reg        cache_we;
reg [13:0] cache_waddr;
reg [24:0] cache_wdata;
// True dual-port, Intel template (new data on a same-port write, which nothing
// reads): port A fills / data reads, port B instruction fetch.
wire [13:0] cache_addr_a = cache_we ? cache_waddr : cache_ra_c;
reg  [24:0] icache_q;
always @(posedge clk) begin
    if (cache_we) begin cache[cache_addr_a] <= cache_wdata; cache_q <= cache_wdata; end
    else cache_q <= cache[cache_addr_a];
end
always @(posedge clk) icache_q <= cache[if_addr[14:1]];

// =====================================================================
// MCLK: CMU -> frequency -> real-time tick
// =====================================================================
wire [31:0] sccr = cmu_word[2];
wire [31:0] pllc = cmu_word[3];
reg  [31:0] mclk_hz;
reg  [31:0] mclk_acc;
// PLL path needs a divide; do it with a small sequential divider
reg  [31:0] div_num, div_q, div_rem;
reg  [3:0]  div_den;
reg  [5:0]  div_cnt;
reg         div_busy;
reg  [31:0] cmu_sig_last;
wire [31:0] cmu_sig = {sccr[23:20], sccr[12], sccr[10:8], sccr[3:2], pllc[7:4], pllc[0], 13'd0} ^ osc3_hz;

always @(posedge clk) begin
    if (rst) begin
        mclk_hz <= osc3_hz; mclk_acc <= 0; mclk_tick <= 0;
        div_busy <= 0; cmu_sig_last <= ~32'd0;
    end else begin
        // tick generator
        if (mclk_hz >= SYS_HZ) begin
            mclk_tick <= 1'b1;
        end else if (mclk_acc + mclk_hz >= SYS_HZ) begin
            mclk_acc  <= mclk_acc + mclk_hz - SYS_HZ;
            mclk_tick <= 1'b1;
        end else begin
            mclk_acc  <= mclk_acc + mclk_hz;
            mclk_tick <= 1'b0;
        end

        // recompute on change
        if (!div_busy && cmu_sig != cmu_sig_last) begin
            cmu_sig_last <= cmu_sig;
            if (sccr[3:2] == 2'd1) mclk_hz <= sccr[12] ? 32'd16384 : 32'd32768;
            else if (sccr[3:2] == 2'd3 && pllc[0]) begin
                div_num  <= osc3_hz * ({28'd0, pllc[7:4]} + 32'd1);
                div_den  <= sccr[23:20];
                div_q    <= 0; div_rem <= 0; div_cnt <= 6'd32;
                div_busy <= 1'b1;
            end else
                mclk_hz <= (osc3_hz >> sccr[10:8]) >> sccr[12];
        end
        if (div_busy) begin
            // restoring division by (den+1)
            if (div_cnt == 0) begin
                mclk_hz  <= sccr[12] ? (div_q >> 1) : div_q;
                div_busy <= 1'b0;
            end else begin
                if ({div_rem[30:0], div_num[31]} >= ({28'd0, div_den} + 32'd1)) begin
                    div_rem <= {div_rem[30:0], div_num[31]} - ({28'd0, div_den} + 32'd1);
                    div_q   <= {div_q[30:0], 1'b1};
                end else begin
                    div_rem <= {div_rem[30:0], div_num[31]};
                    div_q   <= {div_q[30:0], 1'b0};
                end
                div_num <= {div_num[30:0], 1'b0};
                div_cnt <= div_cnt - 1'b1;
            end
        end
    end
end

// =====================================================================
// peripheral register state (the parts with behaviour; the rest lives in io_ram)
// =====================================================================
// Register banks are flat vectors (one non-blocking commit each) with array
// views for reading.
reg [639:0] itc_q;               // 0x300260 .. 0x3002AF
reg [127:0] adc_q;               // 0x300540 .. 0x30054F
reg [383:0] t16r_q;              // 0x300780 .. 0x3007AF  (CRA, CRB, TC, CTL, x7 per timer)
reg [95:0]  t16ck_q;             // 0x3007E0 .. 0x3007EB
reg [95:0]  t16_cnt_q;
reg [5:0]   t16_af_q;
reg [77:0]  t16_pre_q;
reg [63:0]  irr_q;               // 0x300B10 .. 0x300B17
reg [87:0]  rtc_q;               // 0x301900 + 4*i, byte 0
wire [7:0]  itc [0:79];
wire [7:0]  adc [0:15];
wire [7:0]  t16r [0:47];
wire [7:0]  t16ck [0:11];
wire [15:0] t16_cnt [0:5];
wire        t16_afired [0:5];
wire [12:0] t16_pre [0:5];
wire [7:0]  irr [0:7];
wire [7:0]  rtc [0:10];
genvar g;
generate
    for (g = 0; g < 80; g = g + 1) begin : v_itc   assign itc[g]   = itc_q[g*8 +: 8];    end
    for (g = 0; g < 16; g = g + 1) begin : v_adc   assign adc[g]   = adc_q[g*8 +: 8];    end
    for (g = 0; g < 48; g = g + 1) begin : v_t16r  assign t16r[g]  = t16r_q[g*8 +: 8];   end
    for (g = 0; g < 12; g = g + 1) begin : v_t16ck assign t16ck[g] = t16ck_q[g*8 +: 8];  end
    for (g = 0; g < 6;  g = g + 1) begin : v_t16
        assign t16_cnt[g]    = t16_cnt_q[g*16 +: 16];
        assign t16_afired[g] = t16_af_q[g];
        assign t16_pre[g]    = t16_pre_q[g*13 +: 13];
    end
    for (g = 0; g < 8;  g = g + 1) begin : v_irr   assign irr[g]   = irr_q[g*8 +: 8];    end
    for (g = 0; g < 11; g = g + 1) begin : v_rtc   assign rtc[g]   = rtc_q[g*8 +: 8];    end
    for (g = 0; g < 10; g = g + 1) begin : v_cmu   assign cmu_word[g] = cmu_q[g*32 +: 32]; end
endgenerate

// next-state shadows: every producer (timers, RTC, UART, buttons, CPU writes)
// updates these with blocking assignments in a fixed order, then they are
// committed once. This mirrors the sequential C code and avoids lost updates.
reg [7:0]  itc_n [0:79];
reg [7:0]  irr_n [0:7];
reg [7:0]  rtc_n [0:10];
reg [15:0] t16_cnt_n [0:5];
reg        t16_af_n [0:5];
reg [12:0] t16_pre_n [0:5];
reg [639:0] itc_flat; reg [63:0] irr_flat; reg [87:0] rtc_flat;
reg [95:0] cnt_flat; reg [5:0] af_flat; reg [77:0] pre_flat;

`define ITC(a) itc_n[(a) - 32'h300260]

// ---------------------------------------------------------------- ITC scan
reg [7:0] t_en, t_fl, t_lv;
integer p, x;
always @(*) begin
    irq_any = 1'b0; irq_vec = 7'd0; irq_lvl = 3'd0;
    t_en = 8'd0; t_fl = 8'd0; t_lv = 8'd0;
    // ports 0-3 -> 16..19
    for (p = 0; p < 4; p = p + 1) begin
        if (itc[8'h10][p] & itc[8'h20][p]) begin
            t_lv = itc[p / 2];
            if (!irq_any || ((p & 1) ? t_lv[6:4] : t_lv[2:0]) > irq_lvl) begin
                irq_any = 1'b1; irq_vec = 7'd16 + p[6:0];
                irq_lvl = (p & 1) ? t_lv[6:4] : t_lv[2:0];
            end
        end
    end
    // timers: B then A, vectors 30 + 4x
    for (x = 0; x < 6; x = x + 1) begin
        t_en = itc[8'h12 + x / 2]; t_fl = itc[8'h22 + x / 2]; t_lv = itc[8'h06 + x / 2];
        if (t_en[(x & 1) ? 6 : 2] & t_fl[(x & 1) ? 6 : 2]) begin
            if (!irq_any || ((x & 1) ? t_lv[6:4] : t_lv[2:0]) > irq_lvl) begin
                irq_any = 1'b1; irq_vec = 7'd30 + 7'd4 * x[6:0];
                irq_lvl = (x & 1) ? t_lv[6:4] : t_lv[2:0];
            end
        end
        if (t_en[(x & 1) ? 7 : 3] & t_fl[(x & 1) ? 7 : 3]) begin
            if (!irq_any || ((x & 1) ? t_lv[6:4] : t_lv[2:0]) > irq_lvl) begin
                irq_any = 1'b1; irq_vec = 7'd31 + 7'd4 * x[6:0];
                irq_lvl = (x & 1) ? t_lv[6:4] : t_lv[2:0];
            end
        end
    end
    // RTC (bit 2) -> 65
    if (itc[8'h17][2] & itc[8'h27][2]) begin
        t_lv = {5'd0, (itc[8'h0A][6:4] != 0) ? itc[8'h0A][6:4] : 3'd1};
        if (!irq_any || t_lv[2:0] > irq_lvl) begin irq_any = 1; irq_vec = 7'd65; irq_lvl = t_lv[2:0]; end
    end
    // A/D (bit 1) -> 64
    if (itc[8'h17][1] & itc[8'h27][1]) begin
        t_lv = {5'd0, (itc[8'h0A][2:0] != 0) ? itc[8'h0A][2:0] : 3'd1};
        if (!irq_any || t_lv[2:0] > irq_lvl) begin irq_any = 1; irq_vec = 7'd64; irq_lvl = t_lv[2:0]; end
    end
    // IR port activity (bit 3) -> 68 @4
    if (itc[8'h17][3] & itc[8'h27][3])
        if (!irq_any || 3'd4 > irq_lvl) begin irq_any = 1; irq_vec = 7'd68; irq_lvl = 3'd4; end
    // PN512 field -> 88 @4
    if (itc[8'h46][4] & itc[8'h49][4])
        if (!irq_any || 3'd4 > irq_lvl) begin irq_any = 1; irq_vec = 7'd88; irq_lvl = 3'd4; end
    // IR UART bits 3/4/5 -> 60/61/62 @4
    for (p = 3; p <= 5; p = p + 1)
        if (itc[8'h16][p] & itc[8'h26][p])
            if (!irq_any || 3'd4 > irq_lvl) begin irq_any = 1; irq_vec = 7'd57 + p[6:0]; irq_lvl = 3'd4; end
end

always @(posedge clk) begin
    if (rst) step_tokens <= 4'd8;
    else case ({mclk_tick, cpu_retire})
        2'b10: if (step_tokens != 4'd8) step_tokens <= step_tokens + 1'b1;
        2'b01: if (step_tokens != 4'd0) step_tokens <= step_tokens - 1'b1;
        default: ;
    endcase
end

// =====================================================================
// RTC time base: 64 Hz x multiplier
// =====================================================================
localparam integer RTC_DIV = SYS_HZ / 64;
reg [31:0] rtc_acc;
reg        rtc64;
reg [31:0] catch_rem;            // game seconds still owed after a wake
reg        catch_pend;           // state restored, waiting for the Pocket clock

assign catching_up = (catch_rem != 32'd0);
wire [6:0] eff_mult = catching_up ? catch_mult : rtc_mult;
always @(posedge clk) begin
    rtc64 <= 1'b0;
    if (rst) rtc_acc <= 0;
    else if (rtc_acc + {25'd0, eff_mult} >= RTC_DIV) begin
        rtc_acc <= rtc_acc + {25'd0, eff_mult} - RTC_DIV;
        rtc64 <= 1'b1;
    end else rtc_acc <= rtc_acc + {25'd0, eff_mult};
end

// absolute time: Pocket epoch at boot + real seconds since (survives SoC resets)
reg [31:0] now_epoch = 32'd0;
reg        epoch_have = 1'b0;
reg [31:0] sec_div = 32'd0;
reg        sec_tick;
// If the Pocket sends its clock again later (e.g. after being suspended with the
// core frozen), a jump forward is time the game missed: owe it (clock_jump).
reg [31:0] epoch_last = 32'd0;
reg        clock_jump;
reg [31:0] jump_secs;
always @(posedge clk) begin
    sec_tick <= 1'b0;
    clock_jump <= 1'b0;
    if (sec_div == SYS_HZ - 1) begin sec_div <= 0; sec_tick <= 1'b1; end
    else sec_div <= sec_div + 1'b1;
    if (epoch_valid) epoch_last <= epoch_in;
    if (!epoch_have && epoch_valid && epoch_in != 32'd0) begin
        now_epoch <= epoch_in; epoch_have <= 1'b1;
    end else if (epoch_have && epoch_valid && epoch_in != epoch_last) begin
        if (epoch_in > now_epoch + 32'd2) begin
            clock_jump <= 1'b1; jump_secs <= epoch_in - now_epoch;
        end
        now_epoch <= epoch_in;
    end else if (sec_tick && epoch_have)
        now_epoch <= now_epoch + 1'b1;
end

function [8:0] bcd_inc;   // {wrap, value}
    input [7:0] v; input [7:0] wrap_after;
    reg [7:0] n;
    begin
        n = v + 8'd1;
        if (n[3:0] > 4'd9) n = {n[7:4] + 4'd1, 4'd0};
        bcd_inc = (n > wrap_after) ? 9'h1FF : {1'b0, n};
    end
endfunction

// =====================================================================
// LCD controller (ST7735-class, as modelled by lcd.c)
// =====================================================================
reg [7:0]  lcd_cmd;
reg [7:0]  lcd_argc;
reg [7:0]  lcd_args [0:3];
reg [7:0]  lcd_xs, lcd_xe, lcd_ys, lcd_ye, lcd_cx, lcd_cy;
reg [7:0]  lcd_madctl, lcd_colmod;
reg        lcd_sleep_out, lcd_disp_on, lcd_inv;
reg [7:0]  pix0, pix1;
reg [1:0]  pix_n;

// framebuffer: port A (clk) written by the LCD and read for savestates, port B video
reg [15:0] fbram [0:16383];
reg        fb_we;
reg [13:0] fb_addr;
reg [15:0] fb_data;
reg [15:0] fb_q;
always @(posedge clk) begin
    if (fb_we) begin fbram[fb_addr] <= fb_data; fb_q <= fb_data; end
    else fb_q <= fbram[fb_addr];
end
always @(posedge clk_vid) vid_q <= fbram[vid_addr];

assign lcd_visible  = (lcd_sleep_out && lcd_disp_on) || stay_awake;
reg fb_seen = 1'b0;
always @(posedge clk) if (rst) fb_seen <= 1'b0; else if (fb_we) fb_seen <= 1'b1;
assign dbg_status = {fb_seen, lcd_disp_on, lcd_sleep_out, cpu_halted};
assign lcd_inverted = lcd_inv;
assign lcd_bgr      = lcd_madctl[3];

// =====================================================================
// PN512
// =====================================================================
reg        nfc_wr;
reg [7:0]  nfc_byte;
wire       nfc_rep_valid;
wire [7:0] nfc_rep_byte;
reg        nfc_pop;
pn512_lite nfc (
    .clk(clk), .rst(rst | cpu_hold), .host_wr(nfc_wr), .host_byte(nfc_byte),
    .rep_valid(nfc_rep_valid), .rep_byte(nfc_rep_byte), .rep_pop(nfc_pop),
    .ss_out(nfc_ss_out), .ss_wr(ss_ld_we && ss_ld_idx >= SS_NFC_W0),
    .ss_widx(ss_ld_idx - SS_NFC_W0[7:0]), .ss_wdata(ss_ld_data)
);

// =====================================================================
// timer outputs / piezo
// =====================================================================
wire [15:0] t0_cra = {t16r[1], t16r[0]};
wire [15:0] t0_crb = {t16r[3], t16r[2]};
wire        t0_on  = t16r[6][0] && t16r[6][2] && t16ck[0][3] && (t0_cra != 0) && (t0_cra < t0_crb);
assign piezo = t0_on && (t16_cnt[0] < t0_cra) && !catching_up;   // quiet while fast-forwarding

// =====================================================================
// bus sequencer
// =====================================================================
localparam RG_NONE=3'd0, RG_ROM=3'd1, RG_A0=3'd2, RG_IV=3'd3, RG_DS=3'd4, RG_IO=3'd5, RG_LCD=3'd6;

function [2:0] region;
    input [31:0] a; input [31:0] rb; input [31:0] rs;
    begin
        if (a - rb < rs)                                   region = RG_ROM;
        else if (a < 32'h00008000)                         region = RG_A0;
        else if (a >= 32'h00300000 && a < 32'h00302000)    region = RG_IO;
        else if (a >= 32'h00080000 && a < 32'h00083000)    region = RG_IV;
        else if (a >= 32'h00084000 && a < 32'h00085000)    region = RG_DS;
        else if (a == 32'h00600000 || a == 32'h00600001)   region = RG_LCD;
        else                                               region = RG_NONE;
    end
endfunction

localparam B_IDLE=5'd0, B_OP=5'd1, B_RAMRD=5'd2, B_IORD=5'd3, B_NEXT=5'd4,
           B_ROMRD=5'd5, B_CWAIT=5'd6, B_CCHK=5'd7, B_PWAIT=5'd8, B_ROMWR=5'd9,
           B_PROG_RD=5'd10, B_PROG_WR=5'd11, B_PROG_WAIT=5'd12, B_ERASE=5'd13,
           B_ERASE_W=5'd14, B_CCLEAR=5'd15, B_FAST=5'd16, B_IORD2=5'd17, B_RAMRD2=5'd18,
           B_SS_SRC=5'd19, B_SS_W1=5'd20, B_SS_W2=5'd21, B_SS_WR=5'd22, B_SS_WWAIT=5'd23,
           B_SS_LRD=5'd24, B_SS_LWAIT=5'd25, B_SS_APPLY=5'd26, B_SS_FINISH=5'd27,
           B_FW1=5'd28, B_FW2=5'd29;   // fast aligned 32-bit RAM read: low half, high half

reg [4:0]  bst;

// savestate blob layout, 16-bit words in PSRAM bank 1
localparam [15:0] SSW_REG = 16'h0008, SSW_A0 = 16'h0100, SSW_IV = 16'h4100, SSW_DS = 16'h6100,
                  SSW_IO = 16'h6900, SSW_FB = 16'h8900, SSW_END = 16'hC900;
reg [15:0] ss_w;
reg        ss_is_load;
reg [31:0] ss_epoch;
wire [15:0] ss_ra0 = ss_w - SSW_A0, ss_riv = ss_w - SSW_IV, ss_rds = ss_w - SSW_DS,
            ss_rio = ss_w - SSW_IO, ss_rfb = ss_w - SSW_FB;
reg [31:0] s_addr;          // current sub-op address
reg [2:0]  s_left;
reg        s_byte;          // current sub-ops are bytes
reg        s_we, s_wide;
reg [31:0] s_wdata;         // shifted so the current sub-op's data is in [15:0]
reg [31:0] s_acc;
reg [4:0]  s_shift;
reg [2:0]  s_rg;
reg        s_ifetch;

wire [7:0]  sub_wb  = s_wdata[7:0];
wire [15:0] sub_wh  = s_wdata[15:0];

// flash state (mem.c)
reg [2:0]  fl_state;
reg        fl_autosel;
reg [1:0]  fl_busy;
reg [15:0] fl_opdata;
reg        fl_toggle;
reg [21:0] er_ptr, er_end;
reg [15:0] er_val;
reg        er_init;
reg [15:0] prog_val;
reg        prog_byte;       // program a single byte
reg [21:0] r_word;          // word offset of current ROM op
reg [14:0] cc_ptr;
reg        cc_then_next;

// ram addressing
reg [13:0] ram_addr;
reg [12:0] io_addr;
reg [7:0]  a0q_lo, a0q_hi, ivq_lo, ivq_hi, dsq_lo, dsq_hi, ioq;
reg        ram_we_lo, ram_we_hi;
reg [7:0]  ram_wd_lo, ram_wd_hi;
reg        io_we;
reg [7:0]  io_wd;

// While idle, the RAMs and the ROM cache are addressed straight from the CPU
// bus so a single aligned read can be answered one cycle later (fast path).
wire        fast_idle = (bst == B_IDLE) && !ram_we_lo && !ram_we_hi;
wire [31:0] c_off_rom = cpu_addr - rom_base;
// high half of a fast 32-bit read (aligned, so +2 just sets index bit 0)
wire [13:0] fw_hi_idx = (s_rg == RG_A0) ? {s_addr[14:2], 1'b1} :
                        (s_rg == RG_IV) ? {1'b0, s_addr[13:2], 1'b1} : {3'b0, s_addr[11:2], 1'b1};
wire [13:0] ram_ra_c  = (bst == B_FW1) ? fw_hi_idx :
                        !fast_idle ? ram_addr :
                        (cpu_addr < 32'h8000)      ? cpu_addr[14:1] :
                        (cpu_addr[19:12] == 8'h84) ? {3'b0, cpu_addr[11:1]} :
                                                     {1'b0, cpu_addr[13:1]};   // IVRAM 0x80000
assign cache_ra_c = fast_idle ? c_off_rom[14:1] : cache_raddr;
// Port A: data access. While writing, fast_idle is low, so ram_ra_c == ram_addr:
// read and write share one address. Written in Intel's true dual-port template
// (new data on a same-port write; nothing reads it) so each lane maps to one
// M10K TDP RAM instead of being duplicated per read port. Port B: instruction fetch.
reg [7:0] a0b_lo, a0b_hi, ivb_lo, ivb_hi, dsb_lo, dsb_hi;
always @(posedge clk) begin if (ram_we_lo && s_rg == RG_A0) begin a0_lo[ram_ra_c] <= ram_wd_lo; a0q_lo <= ram_wd_lo; end else a0q_lo <= a0_lo[ram_ra_c]; end
always @(posedge clk) begin if (ram_we_hi && s_rg == RG_A0) begin a0_hi[ram_ra_c] <= ram_wd_hi; a0q_hi <= ram_wd_hi; end else a0q_hi <= a0_hi[ram_ra_c]; end
always @(posedge clk) begin if (ram_we_lo && s_rg == RG_IV) begin iv_lo[ram_ra_c[12:0]] <= ram_wd_lo; ivq_lo <= ram_wd_lo; end else ivq_lo <= iv_lo[ram_ra_c[12:0]]; end
always @(posedge clk) begin if (ram_we_hi && s_rg == RG_IV) begin iv_hi[ram_ra_c[12:0]] <= ram_wd_hi; ivq_hi <= ram_wd_hi; end else ivq_hi <= iv_hi[ram_ra_c[12:0]]; end
always @(posedge clk) begin if (ram_we_lo && s_rg == RG_DS) begin ds_lo[ram_ra_c[10:0]] <= ram_wd_lo; dsq_lo <= ram_wd_lo; end else dsq_lo <= ds_lo[ram_ra_c[10:0]]; end
always @(posedge clk) begin if (ram_we_hi && s_rg == RG_DS) begin ds_hi[ram_ra_c[10:0]] <= ram_wd_hi; dsq_hi <= ram_wd_hi; end else dsq_hi <= ds_hi[ram_ra_c[10:0]]; end
always @(posedge clk) begin a0b_lo <= a0_lo[if_addr[14:1]]; a0b_hi <= a0_hi[if_addr[14:1]]; end
always @(posedge clk) begin ivb_lo <= iv_lo[if_addr[13:1]]; ivb_hi <= iv_hi[if_addr[13:1]]; end
always @(posedge clk) begin dsb_lo <= ds_lo[if_addr[11:1]]; dsb_hi <= ds_hi[if_addr[11:1]]; end
always @(posedge clk) begin if (io_we) io_ram[io_addr] <= io_wd; ioq <= io_ram[io_addr]; end

// instruction port answer (for the address registered last cycle)
reg  [27:0] if_r;
always @(posedge clk) if_r <= if_addr;
wire        if_in_rom = fam8 ? (if_r[27:23] == 5'b00100)       // 0x02000000-0x027FFFFF
                             : (if_r[27:22] == 6'b000011);     // 0x00C00000-0x00FFFFFF
wire [7:0]  if_tag    = fam8 ? if_r[22:15] : {1'b0, if_r[21:15]};
wire        if_rom_ok = if_in_rom && icache_q[24] && (icache_q[23:16] == if_tag) &&
                        (fl_busy == 2'd0) && !fl_autosel;
wire        if_in_a0  = (if_r[27:15] == 13'd0);
wire        if_in_iv  = (if_r[27:12] == 16'h0080) || (if_r[27:12] == 16'h0081) || (if_r[27:12] == 16'h0082);
wire        if_in_ds  = (if_r[27:12] == 16'h0084);
assign if_hit  = if_in_rom ? if_rom_ok : (if_in_a0 || if_in_iv || if_in_ds);
assign if_data = if_in_rom ? icache_q[15:0] :
                 if_in_a0  ? {a0b_hi, a0b_lo} :
                 if_in_iv  ? {ivb_hi, ivb_lo} : {dsb_hi, dsb_lo};

// offset of s_addr inside each RAM
wire [31:0] off_a0 = s_addr;
wire [31:0] off_iv = s_addr - 32'h00080000;
wire [31:0] off_ds = s_addr - 32'h00084000;
wire [31:0] off_io = s_addr - 32'h00300000;
wire [31:0] off_rom = s_addr - rom_base;

// ---------------------------------------------------------------- IO read value (combinational, after BRAM latency)
reg [7:0] io_rd;
reg [31:0] ia;
always @(*) begin
    ia = s_addr;
    io_rd = ioq;
    if (ia >= 32'h300260 && ia < 32'h3002B0 && itc_used(ia - 32'h300260)) io_rd = itc[ia - 32'h300260];
    else if (ia == 32'h300380) begin
        io_rd = {1'b0, ((1'b0 == debug_strap_high) ? 1'b1 : 1'b0), 3'b000, ~buttons};
        if (ir_gpio) io_rd[5] = !ir_gpio_mark;   // active-low envelope from the IR receiver
    end
    else if (ia == 32'h300540 || ia == 32'h300541 || ia == 32'h300544 || ia == 32'h300548 || ia == 32'h300549)
        io_rd = adc[ia - 32'h300540];
    else if (ia >= 32'h300780 && ia < 32'h3007B0) begin
        case ((ia - 32'h300780) % 8)
            4: io_rd = t16_cnt[(ia - 32'h300780) / 8][7:0];
            5: io_rd = t16_cnt[(ia - 32'h300780) / 8][15:8];
            7: io_rd = ioq;
            default: io_rd = t16r[ia - 32'h300780];
        endcase
    end
    else if (ia >= 32'h3007E0 && ia < 32'h3007EC) io_rd = t16ck[ia - 32'h3007E0];
    else if (ia >= 32'h300B10 && ia < 32'h300B18) begin
        io_rd = irr[ia - 32'h300B10];
        if (ia == 32'h300B12) io_rd[1] = (tx_timer == 0);
    end
    else if (ia >= 32'h301900 && ia < 32'h30192C && ia[1:0] == 2'b00) io_rd = rtc[(ia - 32'h301900) >> 2];
    else if (ia >= 32'h301B00 && ia < 32'h301B28 && (((ia - 32'h301B00) >> 2) == 2 || ((ia - 32'h301B00) >> 2) == 3 ||
             ((ia - 32'h301B00) >> 2) == 5 || ((ia - 32'h301B00) >> 2) == 9))
        io_rd = cmu_word[(ia - 32'h301B00) >> 2][8 * ia[1:0] +: 8];
    else if (ia == 32'h301714) io_rd = ioq & 8'hBF;      // SIO never busy
end

// ---------------------------------------------------------------- UART / IR TX pacing
reg [19:0] tx_timer;          // counts down to "byte shifted out"
reg        tx_timer_mclk;     // NFC counts MCLK, IR counts clk_sys
assign ir_div = {irr[7][3:0], 16'd0} | {12'd0, irr[6]};
assign ir_tx_en     = irr[3][7];
assign ir_rx_en     = irr[3][6];
assign ir_irda_mode = (irr[4][1:0] == 2'b10);
reg  [7:0] p0_latch;
assign ir_gpio_tx = p0_latch[3];

// =====================================================================
// main sequential block: bus + peripherals
// =====================================================================
reg [2:0]  btn_last;
reg [17:0] rtc_cyc_cnt;       // 64 Hz ticks toward cyclic interrupt
reg [5:0]  rtc_sub;           // 64 Hz ticks toward one second
reg        rst_d;
reg        game_sec;      // blocking: a game second elapsed this cycle
reg [7:0]  cmu_byte_new;
reg [31:0] cmu_merged;
reg [3:0]  cmu_idx;
reg        nfc_rx_pending;
reg [23:0] nfc_rx_age;

integer k;

// IO byte write with side effects (periph_write8 / periph_write32)
task automatic io_write;
    input [31:0] a; input [7:0] v; input wide;
    reg [31:0] o; reg [3:0] tx;
    begin
        o = a - 32'h300000;
        io_we <= 1'b1; io_addr <= o[12:0]; io_wd <= v;
        if (a == 32'h300380) begin
            p0_latch <= v;
            if (ir_gpio) begin ir_fw_wr <= 1'b1; ir_fw_reg <= 4'd8; ir_fw_data <= v; end
        end
        if (a >= 32'h301B00 && a < 32'h301B28) begin
            // CMU: merge into its 32-bit word, then apply the lock rule
            cmu_idx = (a - 32'h301B00) >> 2;
            cmu_merged = cmu_word[cmu_idx];
            cmu_merged[8 * a[1:0] +: 8] = v;
            if (cmu_idx <= 4'd5 && cmu_idx != 4'd9 && cmu_word[9][7:0] != 8'h96)
                io_we <= 1'b0;                                       // protected
            else if (cmu_idx == 4'd2 || cmu_idx == 4'd3 || cmu_idx == 4'd5 || cmu_idx == 4'd9) begin
                io_we <= 1'b0;
                cmu_q[cmu_idx*32 +: 32] <= cmu_merged;
            end
        end
        else if (a >= 32'h300280 && a < 32'h300288 && !wide) `ITC(a) = `ITC(a) & ~v;
        else if (a == 32'h3002A9) `ITC(a) = `ITC(a) & ~v;
        else if (a >= 32'h300260 && a < 32'h3002B0 && itc_used(a - 32'h300260)) `ITC(a) = v;
        else if (a == 32'h301900) begin
            io_we <= 1'b0;
            if (v[0]) rtc_n[0][0] = 1'b0;
        end
        else if (a >= 32'h301900 && a < 32'h30192C && a[1:0] == 2'b00) rtc_n[(a - 32'h301900) >> 2] = v;
        else if (a == 32'h300544 && (v & 8'h06) != 0) begin
            adc_q[4*8 +: 8] <= v;
            adc_q[0*8 +: 16] <= 16'h0350; adc_q[8*8 +: 16] <= 16'h0350;
            itc_n[8'h27] = itc_n[8'h27] | 8'h02;
        end
        else if (a == 32'h300540 || a == 32'h300541 || a == 32'h300544 || a == 32'h300548 || a == 32'h300549)
            adc_q[(a - 32'h300540)*8 +: 8] <= v;
        else if (a >= 32'h300B10 && a < 32'h300B18) begin
            irr_n[a - 32'h300B10] = v;
            ir_fw_wr <= 1'b1; ir_fw_reg <= {1'b0, a[2:0]}; ir_fw_data <= v;
            if (a == 32'h300B10) begin
                // byte goes to the PN512, or out of the IR LED
                if (nfc_pn512) begin nfc_wr <= 1'b1; nfc_byte <= v; end
                else begin ir_tx_strobe <= 1'b1; ir_tx_byte <= v; end
                irr_n[2][5] = 1'b0;
                tx_timer_mclk <= nfc_pn512;
                if (nfc_pn512) tx_timer <= 20'd160 * ({4'd0, ir_div[15:0]} + 20'd1);
                else           tx_timer <= ((ir_div + 20'd1) > 20'd1920) ? 20'd4167 : 20'd833 * (ir_div + 20'd1);
            end
        end
        else if (a >= 32'h300780 && a < 32'h3007B0) begin
            case ((a - 32'h300780) % 8)
                6: begin
                    t16r_q[(a - 32'h300780)*8 +: 8] <= v & 8'hFD;
                    if (v[1]) begin
                        t16_cnt_n[(a - 32'h300780) / 8] = 16'd0;
                        t16_pre_n[(a - 32'h300780) / 8] = 13'd0;
                    end
                end
                4: begin
                    t16_cnt_n[(a - 32'h300780) / 8][7:0] = v;
                    t16_af_n[(a - 32'h300780) / 8] = 1'b0;
                end
                5: t16_cnt_n[(a - 32'h300780) / 8][15:8] = v;
                7: ;                                          // unused byte: io_ram
                default: t16r_q[(a - 32'h300780)*8 +: 8] <= v;
            endcase
        end
        else if (a >= 32'h3007E0 && a < 32'h3007EC) t16ck_q[(a - 32'h3007E0)*8 +: 8] <= v;
        else if (a == 32'h301704 && wide) begin
            if (nfc_pn512) begin nfc_wr <= 1'b1; nfc_byte <= v; end
            irr_n[2][5] = 1'b0;
            tx_timer_mclk <= nfc_pn512;
            tx_timer <= nfc_pn512 ? 20'd160 * ({4'd0, ir_div[15:0]} + 20'd1) : 20'd4167;
        end
    end
endtask

always @(posedge clk) begin
    cpu_ack   <= 1'b0;
    ram_we_lo <= 1'b0; ram_we_hi <= 1'b0;
    io_we     <= 1'b0;
    cache_we  <= 1'b0;
    fb_we     <= 1'b0;
    nfc_wr    <= 1'b0;
    nfc_pop   <= 1'b0;
    rst_d     <= rst;
    ss_done   <= 1'b0;
    ss_ld_we  <= 1'b0;
    ir_tx_strobe <= 1'b0;
    ir_fw_wr  <= 1'b0;
    game_sec   = 1'b0;
    for (k = 0; k < 80; k = k + 1) itc_n[k] = itc[k];
    for (k = 0; k < 8;  k = k + 1) irr_n[k] = irr[k];
    for (k = 0; k < 11; k = k + 1) rtc_n[k] = rtc[k];
    for (k = 0; k < 6;  k = k + 1) begin t16_cnt_n[k] = t16_cnt[k]; t16_af_n[k] = t16_afired[k]; t16_pre_n[k] = t16_pre[k]; end

    if (rst) begin
        bst <= B_IDLE;
        mem_req <= 1'b0;
        cpu_hold <= 1'b1;
        ss_active <= 1'b0; ss_fail <= 1'b0;
        if (ss_save_req) ss_pend_save <= 1'b1;
        if (ss_load_req) ss_pend_load <= 1'b1;
        catch_rem <= 32'd0; catch_pend <= 1'b0;
        fl_state <= 0; fl_autosel <= 0; fl_busy <= 0; fl_toggle <= 0; fl_opdata <= 16'hFFFF;
        itc_q <= 0; adc_q <= 0; t16r_q <= 0; t16ck_q <= 0; irr_q <= 0; cmu_q <= 0;
        t16_cnt_q <= 0; t16_af_q <= 0; t16_pre_q <= 0;
        // RTC: optionally start from the Pocket's clock
        rtc_q <= rtc_sync ? {5'd0, rtc_time_bcd[26:24],     // [10] day of week
                             rtc_date_bcd[23:16],            // [9]  year (two digits)
                             rtc_date_bcd[15:8],             // [8]  month
                             rtc_date_bcd[7:0],              // [7]  day
                             rtc_time_bcd[23:16],            // [6]  hours
                             rtc_time_bcd[15:8],             // [5]  minutes
                             rtc_time_bcd[7:0],              // [4]  seconds
                             32'd0} : 88'd0;
        btn_last <= 3'b000;
        rtc_cyc_cnt <= 0; rtc_sub <= 0;
        tx_timer <= 0; tx_timer_mclk <= 0;
        nfc_rx_pending <= 0; nfc_rx_age <= 0;
        lcd_cmd <= 0; lcd_argc <= 0; lcd_madctl <= 0; lcd_colmod <= 0;
        lcd_sleep_out <= 0; lcd_disp_on <= 0; lcd_inv <= 0; pix_n <= 0;
        lcd_xs <= 0; lcd_xe <= 8'd131; lcd_ys <= 0; lcd_ye <= 8'd161; lcd_cx <= 0; lcd_cy <= 0;
        cc_ptr <= 0;
        er_init <= 1'b0;
        p0_latch <= 8'h00;
    end else begin

        // ---------------------------------------------------- start-up cache clear
        if (!tail_fill) tail_done <= 1'b0;
        if (rst_d) begin
            cc_ptr <= 0; cc_then_next <= 1'b0;
            if (tail_fill && !tail_done && file_size < rom_size[23:0]) begin
                er_ptr <= file_size[22:1]; er_end <= rom_size[22:1];
                er_val <= 16'h0000; er_init <= 1'b1;
                bst <= B_ERASE;
            end else begin
                if (tail_fill) tail_done <= 1'b1;
                bst <= B_CCLEAR;
            end
        end

        // ---------------------------------------------------- buttons -> port interrupt flags
        if (!ss_active) begin
            btn_last <= buttons;
            itc_n[8'h20] = itc_n[8'h20] | {5'd0, buttons & ~btn_last};
        end

        // ---------------------------------------------------- T16 timers (periph.c t16_run)
        if (mclk_tick && !ss_active) begin
            for (k = 0; k < 6; k = k + 1) begin
                if (t16r[k*8+6][0] && t16ck[k*2][3]) begin
                    if (t16_pre_n[k] + 13'd1 >= presc(t16ck[k*2][2:0])) begin
                        t16_pre_n[k] = 13'd0;
                        t16_cnt_n[k] = t16_cnt_n[k] + 16'd1;
                        if ({t16r[k*8+1], t16r[k*8]} != 16'd0 && !t16_af_n[k] &&
                            t16_cnt_n[k] >= {t16r[k*8+1], t16r[k*8]}) begin
                            itc_n[8'h22 + k/2] = itc_n[8'h22 + k/2] | ((k & 1) ? 8'h80 : 8'h08);
                            t16_af_n[k] = 1'b1;
                        end
                        if (t16_cnt_n[k] >= {t16r[k*8+3], t16r[k*8+2]}) begin
                            itc_n[8'h22 + k/2] = itc_n[8'h22 + k/2] | ((k & 1) ? 8'h40 : 8'h04);
                            t16_cnt_n[k] = 16'd0;
                            t16_af_n[k] = 1'b0;
                        end
                    end else
                        t16_pre_n[k] = t16_pre_n[k] + 13'd1;
                end
            end
        end

        // ---------------------------------------------------- RTC (periph.c rtc_tick)
        if (rtc64 && !ss_active) begin
            if (rtc_cyc_cnt + 18'd1 >= rtc_period(rtc_n[1][3:2])) begin
                rtc_cyc_cnt <= 0;
                rtc_n[0][0] = 1'b1;
                if (rtc_n[1][0]) itc_n[8'h27] = itc_n[8'h27] | 8'h04;
            end else rtc_cyc_cnt <= rtc_cyc_cnt + 18'd1;
            if (!rtc_n[2][1] && !rtc_n[3][0]) begin
                if (rtc_sub == 6'd63) begin
                    rtc_sub <= 0;
                    game_sec = 1'b1;
                    rtc_second();
                end else rtc_sub <= rtc_sub + 1'b1;
            end
        end

        // ---------------------------------------------------- UART TX pacing / PN512 replies
        if (tx_timer != 0 && (!tx_timer_mclk || mclk_tick) && !ss_active) begin
            if (tx_timer == 20'd1) begin
                if (nfc_pn512)              itc_n[8'h26] = itc_n[8'h26] | 8'h20;
                else if (itc_n[8'h16][5])   itc_n[8'h26] = itc_n[8'h26] | 8'h20;
                else if (itc_n[8'h16][3])   itc_n[8'h26] = itc_n[8'h26] | 8'h08;
                else if (itc_n[8'h16][4])   itc_n[8'h26] = itc_n[8'h26] | 8'h10;
            end
            tx_timer <= tx_timer - 1'b1;
        end
        if (nfc_pn512 && nfc_rep_valid && irr_n[5] != 8'd0 && !nfc_pop && !ss_active) begin
            if (!irr_n[2][0] || nfc_rx_age >= ({4'd0, ir_div} + 24'd1) * 24'd10240) begin
                irr_n[1] = nfc_rep_byte;
                irr_n[2][0] = 1'b1;
                itc_n[8'h26] = itc_n[8'h26] | 8'h10;
                nfc_pop <= 1'b1;
                nfc_rx_age <= 0;
            end
        end
        if (irr_n[2][0] && mclk_tick && nfc_rx_age != 24'hFFFFFF) nfc_rx_age <= nfc_rx_age + 1'b1;
        // byte from the IR receiver (UART models), only while the firmware has the receiver armed
        if (!nfc_pn512 && ir_rx_valid && irr_n[5] != 8'd0 && !ss_active) begin
            irr_n[1] = ir_rx_byte;
            irr_n[2][0] = 1'b1;
            itc_n[8'h26] = itc_n[8'h26] | 8'h10;
        end

        // ---------------------------------------------------- bus
        case (bst)
        B_CCLEAR: begin
            cache_we <= 1'b1; cache_waddr <= cc_ptr[13:0]; cache_wdata <= 25'd0;
            if (cc_ptr == 15'd16383) begin
                cpu_hold <= 1'b0;
                bst <= cc_then_next ? B_NEXT : B_IDLE;
            end
            cc_ptr <= cc_ptr + 1'b1;
        end

        B_IDLE: begin
            if (!cpu_req && !cpu_ack && !cpu_hold && (cpu_frozen || cpu_stopped) && (ss_pend_save || ss_pend_load)) begin
                // CPU is parked between instructions: run the savestate transfer
                ss_active <= 1'b1;
                ss_is_load <= ss_pend_load;
                ss_pend_save <= 1'b0; ss_pend_load <= 1'b0;
                ss_fail <= 1'b0;
                ss_w <= 16'd0;
                bst <= ss_pend_load ? B_SS_LRD : B_SS_SRC;
            end else if (cpu_req && !cpu_ack && !cpu_hold) begin
                s_addr   <= cpu_addr;
                s_we     <= cpu_we;
                s_wide   <= (cpu_size == 2'd2);
                s_wdata  <= cpu_wdata;
                s_acc    <= 32'd0;
                s_shift  <= 5'd0;
                s_ifetch <= cpu_ifetch;
                s_rg     <= region(cpu_addr, rom_base, rom_size);
                if (region(cpu_addr, rom_base, rom_size) == RG_IO ||
                    region(cpu_addr, rom_base, rom_size) == RG_LCD ||
                    cpu_size == 2'd0 ||
                    (cpu_size == 2'd1 && cpu_addr[0]) ||
                    (cpu_size == 2'd2 && cpu_addr[1:0] != 2'b00)) begin
                    s_byte <= 1'b1;
                    s_left <= (cpu_size == 2'd0) ? 3'd1 : (cpu_size == 2'd1) ? 3'd2 : 3'd4;
                end else begin
                    s_byte <= 1'b0;
                    s_left <= (cpu_size == 2'd2) ? 3'd2 : 3'd1;
                end
                bst <= B_OP;
                // fast paths: byte or aligned half from RAM / ROM cache, aligned word from RAM
                if (!cpu_we && (cpu_size == 2'd0 || (cpu_size == 2'd1 && !cpu_addr[0]))) begin
                    case (region(cpu_addr, rom_base, rom_size))
                        RG_A0, RG_IV, RG_DS: bst <= B_FAST;
                        RG_ROM: if (fl_busy == 2'd0 && !fl_autosel && !cache_we) begin
                            bst <= B_FAST;
                            r_word <= c_off_rom[22:1];
                        end
                        default: ;
                    endcase
                end else if (!cpu_we && cpu_size == 2'd2 && cpu_addr[1:0] == 2'b00) begin
                    case (region(cpu_addr, rom_base, rom_size))
                        RG_A0, RG_IV, RG_DS: bst <= B_FW1;
                        default: ;
                    endcase
                end
            end
        end

        B_OP: begin
            case (s_rg)
            RG_A0, RG_IV, RG_DS: begin
                ram_addr <= (s_rg == RG_A0) ? off_a0[14:1] : (s_rg == RG_IV) ? {1'b0, off_iv[13:1]} : {3'b0, off_ds[11:1]};
                if (s_we) begin
                    if (s_byte) begin
                        ram_we_lo <= ~s_addr[0]; ram_we_hi <= s_addr[0];
                        ram_wd_lo <= sub_wb; ram_wd_hi <= sub_wb;
                        // stay-awake: hold the firmware's idle-sleep flag at zero
                        if (force_awake && s_rg == RG_A0 && s_addr[15:0] == sleep_flag) begin
                            ram_wd_lo <= 8'd0; ram_wd_hi <= 8'd0;
                        end
                    end else begin
                        ram_we_lo <= 1'b1; ram_we_hi <= 1'b1;
                        ram_wd_lo <= sub_wh[7:0]; ram_wd_hi <= sub_wh[15:8];
                        if (force_awake && s_rg == RG_A0 && {s_addr[15:1], 1'b0} == {sleep_flag[15:1], 1'b0}) begin
                            if (sleep_flag[0]) ram_wd_hi <= 8'd0; else ram_wd_lo <= 8'd0;
                        end
                    end
                    bst <= B_NEXT;
                    if (s_left == 3'd1) begin cpu_ack <= 1'b1; bst <= B_IDLE; end
                end else
                    bst <= B_RAMRD;
            end
            RG_IO: begin
                io_addr <= off_io[12:0];
                if (s_we) begin
                    io_write(s_addr, sub_wb, s_wide);
                    bst <= B_NEXT;
                    if (s_left == 3'd1) begin cpu_ack <= 1'b1; bst <= B_IDLE; end
                end else bst <= B_IORD;
            end
            RG_LCD: begin
                if (s_we) lcd_write(s_addr[0], sub_wb);
                bst <= B_NEXT;
                if (s_left == 3'd1) begin cpu_ack <= 1'b1; bst <= B_IDLE; end
            end
            RG_ROM: begin
                r_word <= off_rom[22:1];
                if (s_we) bst <= B_ROMWR;
                else      bst <= B_ROMRD;
            end
            default: bst <= B_NEXT;     // unmapped: reads 0, writes vanish
            endcase
        end

        B_FAST: begin
            // data from the BRAM addressed during B_IDLE is valid now (byte: pick the lane)
            case (s_rg)
                RG_A0, RG_IV, RG_DS: bst <= B_IDLE;          // acknowledged this cycle (fast_ack)
                default: begin // ROM
                    if (cache_q[24] && cache_q[23:16] == r_word[21:14]) begin
                        bst <= B_IDLE;                         // hit: acknowledged this cycle (fast_ack)
                    end else begin
                        mem_req <= 1'b1; mem_we <= 1'b0; mem_addr <= r_word;
                        bst <= B_PWAIT;
                    end
                end
            endcase
        end

        // aligned 32-bit RAM read: low half now, high half addressed this cycle (ram_ra_c)
        B_FW1: begin
            case (s_rg)
                RG_A0:   s_acc[15:0] <= {a0q_hi, a0q_lo};
                RG_IV:   s_acc[15:0] <= {ivq_hi, ivq_lo};
                default: s_acc[15:0] <= {dsq_hi, dsq_lo};
            endcase
            bst <= B_FW2;
        end
        B_FW2: bst <= B_IDLE;                                // acknowledged this cycle (fast_ack)

        B_RAMRD:  bst <= B_RAMRD2;
        B_RAMRD2: begin
            case (s_rg)
                RG_A0: put_data({a0q_hi, a0q_lo});
                RG_IV: put_data({ivq_hi, ivq_lo});
                default: put_data({dsq_hi, dsq_lo});
            endcase
            bst <= B_NEXT;
        end

        B_IORD:  bst <= B_IORD2;
        B_IORD2: begin
            s_acc[s_shift +: 8] <= io_rd;
            // reading B11 consumes the received byte
            if (s_addr == 32'h300B11) irr_n[2][0] = 1'b0;
            if (s_addr == 32'h301700 && s_wide) irr_n[2][0] = 1'b0;
            bst <= B_NEXT;
        end

        // ------------------------------------------------ ROM / flash read
        B_ROMRD: begin
            if (fl_busy != 2'd0) begin
                fl_toggle <= ~fl_toggle;
                fl_busy <= fl_busy - 1'b1;
                put_data({8'h00, ~fl_opdata[7], ~fl_toggle, 6'd0});
                bst <= B_NEXT;
            end else if (fl_autosel) begin
                // word 0: manufacturer 0x0001, otherwise device 0x22F6
                put_data(r_word[7:0] == 8'd0 ? 16'h0001 : 16'h22F6);
                bst <= B_NEXT;
            end else begin
                cache_raddr <= r_word[13:0];
                bst <= B_CWAIT;
            end
        end
        B_CWAIT: bst <= B_CCHK;
        B_CCHK: begin
            if (cache_q[24] && cache_q[23:16] == r_word[21:14]) begin
                put_data(cache_q[15:0]);
                bst <= B_NEXT;
            end else begin
                mem_req <= 1'b1; mem_we <= 1'b0; mem_addr <= r_word;
                bst <= B_PWAIT;
            end
        end
        B_PWAIT: if (mem_ack) begin
            mem_req <= 1'b0;
            cache_we <= 1'b1; cache_waddr <= r_word[13:0];
            cache_wdata <= {1'b1, r_word[21:14], mem_rdata};
            put_data(mem_rdata);
            bst <= B_NEXT;
        end

        // ------------------------------------------------ ROM / flash write (AMD command set)
        B_ROMWR: begin
            bst <= B_NEXT;
            if (fl_state == 3'd3) begin
                // program: new = old & data
                prog_byte <= s_byte;
                prog_val  <= s_byte ? (s_addr[0] ? {sub_wb, 8'hFF} : {8'hFF, sub_wb}) : sub_wh;
                fl_state  <= 3'd0;
                cache_raddr <= r_word[13:0];
                bst <= B_PROG_RD;
            end else if (sub_wb == 8'hF0) begin
                fl_state <= 3'd0; fl_autosel <= 1'b0;
            end else begin
                case (fl_state)
                    3'd0: if (sub_wb == 8'hAA) fl_state <= 3'd1;
                    3'd1: fl_state <= (sub_wb == 8'h55) ? 3'd2 : 3'd0;
                    3'd2: begin
                        if (sub_wb == 8'hA0)      fl_state <= 3'd3;
                        else if (sub_wb == 8'h80) fl_state <= 3'd4;
                        else if (sub_wb == 8'h90) begin fl_autosel <= 1'b1; fl_state <= 3'd0; end
                        else fl_state <= 3'd0;
                    end
                    3'd4: fl_state <= (sub_wb == 8'hAA) ? 3'd5 : 3'd0;
                    3'd5: fl_state <= (sub_wb == 8'h55) ? 3'd6 : 3'd0;
                    3'd6: begin
                        fl_state <= 3'd0;
                        if (sub_wb == 8'h30) begin
                            // sector erase: 8 KiB sectors in the boot 64 KiB, else 64 KiB
                            if (flash_top_boot ? (off_rom >= rom_size - 32'h10000) : (off_rom < 32'h10000)) begin
                                er_ptr <= {r_word[21:12], 12'd0};
                                er_end <= {r_word[21:12], 12'd0} + 22'h1000;
                            end else begin
                                er_ptr <= {r_word[21:15], 15'd0};
                                er_end <= {r_word[21:15], 15'd0} + 22'h8000;
                            end
                            fl_busy <= 2'd3; fl_opdata <= 16'hFFFF; fl_toggle <= 1'b0;
                            er_val <= 16'hFFFF; er_init <= 1'b0;
                            bst <= B_ERASE;
                        end else if (sub_wb == 8'h10) begin
                            er_ptr <= 22'd0;
                            er_end <= rom_size[22:1];
                            er_val <= 16'hFFFF; er_init <= 1'b0;
                            bst <= B_ERASE;
                        end
                    end
                    default: fl_state <= 3'd0;
                endcase
            end
        end
        B_PROG_RD: bst <= B_PROG_WR;    // wait for cache_q
        B_PROG_WR: begin
            if (cache_q[24] && cache_q[23:16] == r_word[21:14]) begin
                mem_req <= 1'b1; mem_we <= 1'b1; mem_addr <= r_word;
                mem_wdata <= cache_q[15:0] & prog_val;
                prog_val  <= cache_q[15:0] & prog_val;
                bst <= B_PROG_WAIT;
            end else begin
                // fetch the old word first
                mem_req <= 1'b1; mem_we <= 1'b0; mem_addr <= r_word;
                bst <= B_PROG_WAIT;
            end
        end
        B_PROG_WAIT: if (mem_ack) begin
            mem_req <= 1'b0;
            if (!mem_we) begin
                // old value arrived: now write
                mem_req <= 1'b1; mem_we <= 1'b1;
                mem_wdata <= mem_rdata & prog_val;
                prog_val  <= mem_rdata & prog_val;
            end else begin
                cache_we <= 1'b1; cache_waddr <= r_word[13:0];
                cache_wdata <= {1'b1, r_word[21:14], prog_val};
                fl_busy <= 2'd3; fl_toggle <= 1'b0;
                fl_opdata <= prog_byte ? {8'hFF, (s_addr[0] ? prog_val[15:8] : prog_val[7:0])} : prog_val;
                bst <= B_NEXT;
            end
        end

        B_ERASE: begin
            if (er_ptr == er_end) begin
                // invalidate the whole cache, then finish the bus op
                cc_ptr <= 0;
                cc_then_next <= !er_init;
                if (er_init) tail_done <= 1'b1;
                er_init <= 1'b0;
                bst <= B_CCLEAR;
            end else begin
                mem_req <= 1'b1; mem_we <= 1'b1; mem_addr <= er_ptr; mem_wdata <= er_val;
                bst <= B_ERASE_W;
            end
        end
        B_ERASE_W: if (mem_ack) begin
            mem_req <= 1'b0;
            er_ptr <= er_ptr + 1'b1;
            bst <= B_ERASE;
        end

        // ------------------------------------------------ savestate: dump
        B_SS_SRC: begin
            // address the source of word ss_w
            ram_addr <= (ss_w >= SSW_DS) ? {3'd0, ss_rds[10:0]} : (ss_w >= SSW_IV) ? {1'b0, ss_riv[12:0]} : ss_ra0[13:0];
            io_addr  <= ss_rio[12:0];
            fb_addr  <= ss_rfb[13:0];
            bst <= B_SS_W1;
        end
        B_SS_W1: bst <= B_SS_W2;
        B_SS_W2: bst <= B_SS_WR;
        B_SS_WR: begin
            mem_req <= 1'b1; mem_we <= 1'b1; mem_addr <= {6'd0, ss_w};
            if (ss_w < SSW_REG) begin
                case (ss_w[2:0])
                    3'd0: mem_wdata <= 16'h5453;              // "TS"
                    3'd1: mem_wdata <= 16'h0001;              // blob version
                    3'd2: mem_wdata <= {13'd0, model};
                    3'd4: mem_wdata <= now_epoch[15:0];
                    3'd5: mem_wdata <= now_epoch[31:16];
                    3'd6: mem_wdata <= {15'd0, epoch_have};
                    default: mem_wdata <= 16'h0000;
                endcase
            end else if (ss_w < SSW_A0) begin
                mem_wdata <= (ss_w - SSW_REG < SS_WORDS) ? ss_img[(ss_w - SSW_REG) * 16 +: 16] : 16'h0000;
            end
            else if (ss_w < SSW_IV) mem_wdata <= {a0q_hi, a0q_lo};
            else if (ss_w < SSW_DS) mem_wdata <= {ivq_hi, ivq_lo};
            else if (ss_w < SSW_IO) mem_wdata <= {dsq_hi, dsq_lo};
            else if (ss_w < SSW_FB) mem_wdata <= {8'd0, ioq};
            else                    mem_wdata <= fb_q;
            bst <= B_SS_WWAIT;
        end
        B_SS_WWAIT: if (mem_ack) begin
            mem_req <= 1'b0;
            ss_w <= ss_w + 1'b1;
            bst <= (ss_w == SSW_END - 1) ? B_SS_FINISH : B_SS_SRC;
        end

        // ------------------------------------------------ savestate: restore
        B_SS_LRD: begin
            mem_req <= 1'b1; mem_we <= 1'b0; mem_addr <= {6'd0, ss_w};
            bst <= B_SS_LWAIT;
        end
        B_SS_LWAIT: if (mem_ack) begin
            mem_req <= 1'b0;
            ss_w <= ss_w + 1'b1;
            bst <= (ss_w == SSW_END - 1) ? B_SS_APPLY : B_SS_LRD;
            if (ss_w < SSW_REG) begin
                if ((ss_w == 16'd0 && mem_rdata != 16'h5453) ||
                    (ss_w == 16'd1 && mem_rdata != 16'h0001) ||
                    (ss_w == 16'd2 && mem_rdata[2:0] != model)) begin
                    ss_fail <= 1'b1;
                    bst <= B_SS_FINISH;           // foreign blob: keep running as is
                end
                if (ss_w == 16'd4) ss_epoch[15:0]  <= mem_rdata;
                if (ss_w == 16'd5) ss_epoch[31:16] <= mem_rdata;
                if (ss_w == 16'd6 && !mem_rdata[0]) ss_epoch <= 32'd0;
            end else if (ss_w < SSW_REG + SS_WORDS) begin
                ss_ld_we <= 1'b1; ss_ld_idx <= ss_w[7:0] - SSW_REG[7:0]; ss_ld_data <= mem_rdata;
            end else if (ss_w < SSW_A0) begin
                // padding
            end else if (ss_w < SSW_IV) begin
                s_rg <= RG_A0; ram_addr <= ss_ra0[13:0];
                ram_we_lo <= 1'b1; ram_we_hi <= 1'b1; ram_wd_lo <= mem_rdata[7:0]; ram_wd_hi <= mem_rdata[15:8];
            end else if (ss_w < SSW_DS) begin
                s_rg <= RG_IV; ram_addr <= {1'b0, ss_riv[12:0]};
                ram_we_lo <= 1'b1; ram_we_hi <= 1'b1; ram_wd_lo <= mem_rdata[7:0]; ram_wd_hi <= mem_rdata[15:8];
            end else if (ss_w < SSW_IO) begin
                s_rg <= RG_DS; ram_addr <= {3'd0, ss_rds[10:0]};
                ram_we_lo <= 1'b1; ram_we_hi <= 1'b1; ram_wd_lo <= mem_rdata[7:0]; ram_wd_hi <= mem_rdata[15:8];
            end else if (ss_w < SSW_FB) begin
                io_addr <= ss_rio[12:0]; io_we <= 1'b1; io_wd <= mem_rdata[7:0];
            end else begin
                fb_addr <= ss_rfb[13:0]; fb_we <= 1'b1; fb_data <= mem_rdata;
            end
        end
        B_SS_APPLY: begin
            // owe the game the time the Pocket was asleep
            // the Pocket may send its clock before or after handing the state back:
            // compute the owed time as soon as both are known (see below)
            catch_pend <= (ss_epoch != 32'd0);
            catch_rem  <= 32'd0;
            bst <= B_SS_FINISH;
        end
        B_SS_FINISH: begin
            ss_active <= 1'b0;
            ss_done <= 1'b1;
            bst <= B_IDLE;
        end

        // ------------------------------------------------ advance to next sub-op / ack
        B_NEXT: begin
            if (s_left == 3'd1) begin
                cpu_ack <= 1'b1;
                bst <= B_IDLE;
            end else begin
                s_left  <= s_left - 1'b1;
                s_addr  <= s_addr + (s_byte ? 32'd1 : 32'd2);
                s_shift <= s_shift + (s_byte ? 5'd8 : 5'd16);
                s_wdata <= s_byte ? (s_wdata >> 8) : (s_wdata >> 16);
                bst <= B_OP;
            end
        end

        default: bst <= B_IDLE;
        endcase

        // commit next-state shadows
        for (k = 0; k < 80; k = k + 1) itc_flat[k*8 +: 8] = itc_n[k];
        for (k = 0; k < 8;  k = k + 1) irr_flat[k*8 +: 8] = irr_n[k];
        for (k = 0; k < 11; k = k + 1) rtc_flat[k*8 +: 8] = rtc_n[k];
        for (k = 0; k < 6;  k = k + 1) begin
            cnt_flat[k*16 +: 16] = t16_cnt_n[k]; af_flat[k] = t16_af_n[k]; pre_flat[k*13 +: 13] = t16_pre_n[k];
        end
        itc_q <= itc_flat; irr_q <= irr_flat; rtc_q <= rtc_flat;
        t16_cnt_q <= cnt_flat; t16_af_q <= af_flat; t16_pre_q <= pre_flat;

        // savestate requests wait for the CPU to park
        if (ss_save_req) ss_pend_save <= 1'b1;
        if (ss_load_req) ss_pend_load <= 1'b1;

        // catch-up: starts once the restored state and the Pocket clock are both known
        if (catch_pend && epoch_have && !ss_active) begin
            catch_pend <= 1'b0;
            if (catch_mult != 7'd0 && now_epoch > ss_epoch)
                catch_rem <= ((now_epoch - ss_epoch) > 32'd2592000) ? 32'd2592000 : (now_epoch - ss_epoch);
        end
        // a later Pocket clock update jumped forward: owe the game that time too
        else if (clock_jump && catch_mult != 7'd0 && !ss_active) begin
            catch_rem <= catch_rem + ((jump_secs > 32'd2592000) ? 32'd2592000 : jump_secs);
        end
        // +1 per real second, -1 per game second, until even
        else if (catching_up && !ss_active) begin
            if (rtc_n[2][1] || rtc_n[3][0]) catch_rem <= 32'd0;              // game clock stopped
            else catch_rem <= catch_rem + {31'd0, sec_tick} - {31'd0, game_sec};
        end

        if (ss_ld_we && ss_ld_idx < SS_SOC_WORDS) begin
            ss_tmp = ss_soc_img;
            ss_tmp[ss_ld_idx*16 +: 16] = ss_ld_data;
            itc_q[7:0] <= ss_tmp[7:0];
            itc_q[15:8] <= ss_tmp[15:8];
            itc_q[23:16] <= ss_tmp[23:16];
            itc_q[31:24] <= ss_tmp[31:24];
            itc_q[39:32] <= ss_tmp[39:32];
            itc_q[47:40] <= ss_tmp[47:40];
            itc_q[55:48] <= ss_tmp[55:48];
            itc_q[63:56] <= ss_tmp[63:56];
            itc_q[71:64] <= ss_tmp[71:64];
            itc_q[79:72] <= ss_tmp[79:72];
            itc_q[87:80] <= ss_tmp[87:80];
            itc_q[135:128] <= ss_tmp[95:88];
            itc_q[143:136] <= ss_tmp[103:96];
            itc_q[151:144] <= ss_tmp[111:104];
            itc_q[159:152] <= ss_tmp[119:112];
            itc_q[167:160] <= ss_tmp[127:120];
            itc_q[175:168] <= ss_tmp[135:128];
            itc_q[183:176] <= ss_tmp[143:136];
            itc_q[191:184] <= ss_tmp[151:144];
            itc_q[263:256] <= ss_tmp[159:152];
            itc_q[271:264] <= ss_tmp[167:160];
            itc_q[279:272] <= ss_tmp[175:168];
            itc_q[287:280] <= ss_tmp[183:176];
            itc_q[295:288] <= ss_tmp[191:184];
            itc_q[303:296] <= ss_tmp[199:192];
            itc_q[311:304] <= ss_tmp[207:200];
            itc_q[319:312] <= ss_tmp[215:208];
            itc_q[567:560] <= ss_tmp[223:216];
            itc_q[591:584] <= ss_tmp[231:224];
            adc_q[7:0] <= ss_tmp[239:232];
            adc_q[15:8] <= ss_tmp[247:240];
            adc_q[39:32] <= ss_tmp[255:248];
            adc_q[71:64] <= ss_tmp[263:256];
            adc_q[79:72] <= ss_tmp[271:264];
            t16r_q[7:0] <= ss_tmp[279:272];
            t16r_q[15:8] <= ss_tmp[287:280];
            t16r_q[23:16] <= ss_tmp[295:288];
            t16r_q[31:24] <= ss_tmp[303:296];
            t16r_q[55:48] <= ss_tmp[311:304];
            t16r_q[71:64] <= ss_tmp[319:312];
            t16r_q[79:72] <= ss_tmp[327:320];
            t16r_q[87:80] <= ss_tmp[335:328];
            t16r_q[95:88] <= ss_tmp[343:336];
            t16r_q[119:112] <= ss_tmp[351:344];
            t16r_q[135:128] <= ss_tmp[359:352];
            t16r_q[143:136] <= ss_tmp[367:360];
            t16r_q[151:144] <= ss_tmp[375:368];
            t16r_q[159:152] <= ss_tmp[383:376];
            t16r_q[183:176] <= ss_tmp[391:384];
            t16r_q[199:192] <= ss_tmp[399:392];
            t16r_q[207:200] <= ss_tmp[407:400];
            t16r_q[215:208] <= ss_tmp[415:408];
            t16r_q[223:216] <= ss_tmp[423:416];
            t16r_q[247:240] <= ss_tmp[431:424];
            t16r_q[263:256] <= ss_tmp[439:432];
            t16r_q[271:264] <= ss_tmp[447:440];
            t16r_q[279:272] <= ss_tmp[455:448];
            t16r_q[287:280] <= ss_tmp[463:456];
            t16r_q[311:304] <= ss_tmp[471:464];
            t16r_q[327:320] <= ss_tmp[479:472];
            t16r_q[335:328] <= ss_tmp[487:480];
            t16r_q[343:336] <= ss_tmp[495:488];
            t16r_q[351:344] <= ss_tmp[503:496];
            t16r_q[375:368] <= ss_tmp[511:504];
            t16ck_q <= ss_tmp[607:512];
            t16_cnt_q <= ss_tmp[703:608];
            t16_af_q <= ss_tmp[709:704];
            t16_pre_q <= ss_tmp[787:710];
            irr_q <= ss_tmp[851:788];
            rtc_q <= ss_tmp[939:852];
            cmu_q[95:64] <= ss_tmp[971:940];
            cmu_q[127:96] <= ss_tmp[1003:972];
            cmu_q[191:160] <= ss_tmp[1035:1004];
            cmu_q[319:288] <= ss_tmp[1067:1036];
            btn_last <= ss_tmp[1070:1068];
            rtc_sub <= ss_tmp[1076:1071];
            rtc_cyc_cnt <= ss_tmp[1094:1077];
            fl_state <= ss_tmp[1097:1095];
            fl_autosel <= ss_tmp[1098:1098];
            fl_busy <= ss_tmp[1100:1099];
            fl_opdata <= ss_tmp[1116:1101];
            fl_toggle <= ss_tmp[1117:1117];
            lcd_cmd <= ss_tmp[1125:1118];
            lcd_argc <= ss_tmp[1133:1126];
            lcd_args[0] <= ss_tmp[1141:1134];
            lcd_args[1] <= ss_tmp[1149:1142];
            lcd_args[2] <= ss_tmp[1157:1150];
            lcd_args[3] <= ss_tmp[1165:1158];
            lcd_xs <= ss_tmp[1173:1166];
            lcd_xe <= ss_tmp[1181:1174];
            lcd_ys <= ss_tmp[1189:1182];
            lcd_ye <= ss_tmp[1197:1190];
            lcd_cx <= ss_tmp[1205:1198];
            lcd_cy <= ss_tmp[1213:1206];
            lcd_madctl <= ss_tmp[1221:1214];
            lcd_colmod <= ss_tmp[1229:1222];
            lcd_sleep_out <= ss_tmp[1230:1230];
            lcd_disp_on <= ss_tmp[1231:1231];
            lcd_inv <= ss_tmp[1232:1232];
            pix0 <= ss_tmp[1240:1233];
            pix1 <= ss_tmp[1248:1241];
            pix_n <= ss_tmp[1250:1249];
        end
    end
end

assign ss_soc_img = {13'd0, pix_n, pix1, pix0, lcd_inv, lcd_disp_on, lcd_sleep_out, lcd_colmod, lcd_madctl, lcd_cy, lcd_cx, lcd_ye, lcd_ys, lcd_xe, lcd_xs, lcd_args[3], lcd_args[2], lcd_args[1], lcd_args[0], lcd_argc, lcd_cmd, fl_toggle, fl_opdata, fl_busy, fl_autosel, fl_state, rtc_cyc_cnt, rtc_sub, btn_last, cmu_q[319:288], cmu_q[191:160], cmu_q[127:96], cmu_q[95:64], rtc_q, irr_q, t16_pre_q, t16_af_q, t16_cnt_q, t16ck_q, t16r_q[375:368], t16r_q[351:344], t16r_q[343:336], t16r_q[335:328], t16r_q[327:320], t16r_q[311:304], t16r_q[287:280], t16r_q[279:272], t16r_q[271:264], t16r_q[263:256], t16r_q[247:240], t16r_q[223:216], t16r_q[215:208], t16r_q[207:200], t16r_q[199:192], t16r_q[183:176], t16r_q[159:152], t16r_q[151:144], t16r_q[143:136], t16r_q[135:128], t16r_q[119:112], t16r_q[95:88], t16r_q[87:80], t16r_q[79:72], t16r_q[71:64], t16r_q[55:48], t16r_q[31:24], t16r_q[23:16], t16r_q[15:8], t16r_q[7:0], adc_q[79:72], adc_q[71:64], adc_q[39:32], adc_q[15:8], adc_q[7:0], itc_q[591:584], itc_q[567:560], itc_q[319:312], itc_q[311:304], itc_q[303:296], itc_q[295:288], itc_q[287:280], itc_q[279:272], itc_q[271:264], itc_q[263:256], itc_q[191:184], itc_q[183:176], itc_q[175:168], itc_q[167:160], itc_q[159:152], itc_q[151:144], itc_q[143:136], itc_q[135:128], itc_q[87:80], itc_q[79:72], itc_q[71:64], itc_q[63:56], itc_q[55:48], itc_q[47:40], itc_q[39:32], itc_q[31:24], itc_q[23:16], itc_q[15:8], itc_q[7:0]};

// cpu read data = accumulated sub-op data
// Fast reads acknowledge in the cycle the RAM / cache data appears (B_FAST hit,
// B_FW2), so the CPU can use it immediately instead of one cycle later.
reg         fast_ack;
reg  [31:0] fast_data;
always @(*) begin
    fast_ack = 1'b0; fast_data = 32'd0;
    if (bst == B_FAST) begin
        case (s_rg)
            RG_A0: begin fast_ack = 1'b1; fast_data = s_byte ? {24'd0, s_addr[0] ? a0q_hi : a0q_lo} : {16'd0, a0q_hi, a0q_lo}; end
            RG_IV: begin fast_ack = 1'b1; fast_data = s_byte ? {24'd0, s_addr[0] ? ivq_hi : ivq_lo} : {16'd0, ivq_hi, ivq_lo}; end
            RG_DS: begin fast_ack = 1'b1; fast_data = s_byte ? {24'd0, s_addr[0] ? dsq_hi : dsq_lo} : {16'd0, dsq_hi, dsq_lo}; end
            default: if (cache_q[24] && cache_q[23:16] == r_word[21:14]) begin
                fast_ack = 1'b1;
                fast_data = s_byte ? {24'd0, s_addr[0] ? cache_q[15:8] : cache_q[7:0]} : {16'd0, cache_q[15:0]};
            end
        endcase
    end else if (bst == B_FW2) begin
        fast_ack = 1'b1;
        case (s_rg)
            RG_A0:   fast_data = {a0q_hi, a0q_lo, s_acc[15:0]};
            RG_IV:   fast_data = {ivq_hi, ivq_lo, s_acc[15:0]};
            default: fast_data = {dsq_hi, dsq_lo, s_acc[15:0]};
        endcase
    end
end
assign cpu_ack_w = cpu_ack | fast_ack;
always @(*) cpu_rdata = fast_ack ? fast_data : s_acc;

// ---------------------------------------------------------------- helpers used above
// ITC bytes the hardware acts on (levels, enables, flags, PN512 field); the rest is plain RAM
function itc_used; input [31:0] o;
    itc_used = (o <= 32'h0A) || (o >= 32'h10 && o <= 32'h17) || (o >= 32'h20 && o <= 32'h27) ||
               (o == 32'h46) || (o == 32'h49);
endfunction
function [12:0] presc; input [2:0] s;
    case (s)
        3'd0: presc = 13'd1;    3'd1: presc = 13'd2;    3'd2: presc = 13'd4;    3'd3: presc = 13'd16;
        3'd4: presc = 13'd64;   3'd5: presc = 13'd256;  3'd6: presc = 13'd1024; default: presc = 13'd4096;
    endcase
endfunction

function [17:0] rtc_period; input [1:0] s;   // in 64 Hz ticks
    case (s)
        2'd0: rtc_period = 18'd1;
        2'd1: rtc_period = 18'd64;
        2'd2: rtc_period = 18'd3840;
        default: rtc_period = 18'd230400;
    endcase
endfunction

// store data for the current sub-op into the accumulator
task automatic put_data; input [15:0] d;
    begin
        if (s_byte) s_acc[s_shift +: 8]  <= s_addr[0] ? d[15:8] : d[7:0];
        else        s_acc[s_shift +: 16] <= d;
        // flash status / autoselect use the low byte on byte reads (mem.c flash_read8)
        if (s_byte && s_rg == RG_ROM && fl_busy != 2'd0) s_acc[s_shift +: 8] <= d[7:0];
        if (s_byte && s_rg == RG_ROM && fl_busy == 2'd0 && fl_autosel)
            s_acc[s_shift +: 8] <= s_addr[0] ? d[15:8] : d[7:0];
    end
endtask

task automatic rtc_second;
    reg [8:0] v;
    reg [7:0] dim;
    reg [4:0] mi;
    begin
        v = bcd_inc(rtc_n[4], 8'h59); rtc_n[4] = v[8] ? 8'h00 : v[7:0];
        if (v[8]) begin
            v = bcd_inc(rtc_n[5], 8'h59); rtc_n[5] = v[8] ? 8'h00 : v[7:0];
            if (v[8]) begin
                v = bcd_inc(rtc_n[6], 8'h23); rtc_n[6] = v[8] ? 8'h00 : v[7:0];
                if (v[8]) begin
                    rtc_n[10] = (rtc_n[10] == 8'd6) ? 8'd0 : rtc_n[10] + 8'd1;
                    mi = rtc_n[8][4] * 5'd10 + {1'b0, rtc_n[8][3:0]};
                    case (mi)
                        5'd2: dim = (rtc_n[9][3:0] % 4 == 0) ? 8'h29 : 8'h28;
                        5'd4, 5'd6, 5'd9, 5'd11: dim = 8'h30;
                        default: dim = 8'h31;
                    endcase
                    v = bcd_inc(rtc_n[7], dim); rtc_n[7] = v[8] ? 8'h01 : v[7:0];
                    if (v[8]) begin
                        v = bcd_inc(rtc_n[8], 8'h12); rtc_n[8] = v[8] ? 8'h01 : v[7:0];
                        if (v[8]) begin
                            v = bcd_inc(rtc_n[9], 8'h99); rtc_n[9] = v[8] ? 8'h00 : v[7:0];
                        end
                    end
                end
            end
        end
    end
endtask

// LCD byte port (lcd.c)
task automatic lcd_write; input is_data; input [7:0] d;
    reg [15:0] px;
    begin
        if (!is_data) begin
            // finish previous command
            if (lcd_cmd == 8'h2A && lcd_argc >= 4) begin
                lcd_xs <= lcd_args[1]; lcd_xe <= lcd_args[3]; lcd_cx <= lcd_args[1];
            end
            if (lcd_cmd == 8'h2B && lcd_argc >= 4) begin
                lcd_ys <= lcd_args[1]; lcd_ye <= lcd_args[3]; lcd_cy <= lcd_args[1];
            end
            lcd_cmd <= d; lcd_argc <= 0; pix_n <= 0;
            case (d)
                8'h01: begin
                    lcd_madctl <= 0; lcd_sleep_out <= 0; lcd_disp_on <= 0; lcd_inv <= 0;
                    lcd_xs <= 0; lcd_xe <= 8'd131; lcd_ys <= 0; lcd_ye <= 8'd161;
                end
                8'h10: lcd_sleep_out <= 1'b0;
                8'h11: lcd_sleep_out <= 1'b1;
                8'h20: lcd_inv <= 1'b0;
                8'h21: lcd_inv <= 1'b1;
                8'h28: lcd_disp_on <= 1'b0;
                8'h29: lcd_disp_on <= 1'b1;
                8'h2C: begin
                    // C applies the pending 2A/2B window before this, so use it here too
                    if (lcd_cmd == 8'h2A && lcd_argc >= 4) lcd_cx <= lcd_args[1]; else lcd_cx <= lcd_xs;
                    if (lcd_cmd == 8'h2B && lcd_argc >= 4) lcd_cy <= lcd_args[1]; else lcd_cy <= lcd_ys;
                end
                default: ;
            endcase
        end else if (lcd_cmd == 8'h2C) begin
            if (lcd_colmod[3:0] == 4'h5) begin
                if (pix_n == 2'd0) begin pix0 <= d; pix_n <= 2'd1; end
                else begin
                    pix_n <= 2'd0;
                    px = {pix0, d};
                    put_px(px);
                end
            end else begin
                if (pix_n == 2'd0) begin pix0 <= d; pix_n <= 2'd1; end
                else if (pix_n == 2'd1) begin pix1 <= d; pix_n <= 2'd2; end
                else begin
                    pix_n <= 2'd0;
                    px = {pix0[7:3], pix1[7:2], d[7:3]};
                    put_px(px);
                end
            end
        end else begin
            if (lcd_argc < 8'd4) lcd_args[lcd_argc[1:0]] <= d;
            if (lcd_argc != 8'hFF) lcd_argc <= lcd_argc + 1'b1;
            if (lcd_cmd == 8'h36 && lcd_argc == 0) lcd_madctl <= d;
            if (lcd_cmd == 8'h3A && lcd_argc == 0) lcd_colmod <= d;
        end
    end
endtask

task automatic put_px; input [15:0] px;
    begin
        if (lcd_cx < 8'd128 && lcd_cy < 8'd128) begin
            fb_we <= 1'b1;
            fb_addr <= {lcd_cy[6:0], lcd_cx[6:0]};
            fb_data <= px;
        end
        if (lcd_cx >= lcd_xe) begin
            lcd_cx <= lcd_xs;
            lcd_cy <= (lcd_cy >= lcd_ye) ? lcd_ys : lcd_cy + 8'd1;
        end else
            lcd_cx <= lcd_cx + 8'd1;
    end
endtask

endmodule

`default_nettype wire
