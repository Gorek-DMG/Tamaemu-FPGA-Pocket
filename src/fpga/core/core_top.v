//
// Tamagotchi colour (S1C33) core for the Analogue Pocket - top level
// Instantiated by apf_top. Based on the openFPGA core template.
//

`default_nettype none

module core_top (

//
// physical connections
//

///////////////////////////////////////////////////
// clock inputs 74.25mhz. not phase aligned, so treat these domains as asynchronous

input   wire            clk_74a, // mainclk1
input   wire            clk_74b, // mainclk1 

///////////////////////////////////////////////////
// cartridge interface
// switches between 3.3v and 5v mechanically
// output enable for multibit translators controlled by pic32

// GBA AD[15:8]
inout   wire    [7:0]   cart_tran_bank2,
output  wire            cart_tran_bank2_dir,

// GBA AD[7:0]
inout   wire    [7:0]   cart_tran_bank3,
output  wire            cart_tran_bank3_dir,

// GBA A[23:16]
inout   wire    [7:0]   cart_tran_bank1,
output  wire            cart_tran_bank1_dir,

// GBA [7] PHI#
// GBA [6] WR#
// GBA [5] RD#
// GBA [4] CS1#/CS#
//     [3:0] unwired
inout   wire    [7:4]   cart_tran_bank0,
output  wire            cart_tran_bank0_dir,

// GBA CS2#/RES#
inout   wire            cart_tran_pin30,
output  wire            cart_tran_pin30_dir,
// when GBC cart is inserted, this signal when low or weak will pull GBC /RES low with a special circuit
// the goal is that when unconfigured, the FPGA weak pullups won't interfere.
// thus, if GBC cart is inserted, FPGA must drive this high in order to let the level translators
// and general IO drive this pin.
output  wire            cart_pin30_pwroff_reset,

// GBA IRQ/DRQ
inout   wire            cart_tran_pin31,
output  wire            cart_tran_pin31_dir,

// infrared
input   wire            port_ir_rx,
output  wire            port_ir_tx,
output  wire            port_ir_rx_disable, 

// GBA link port
inout   wire            port_tran_si,
output  wire            port_tran_si_dir,
inout   wire            port_tran_so,
output  wire            port_tran_so_dir,
inout   wire            port_tran_sck,
output  wire            port_tran_sck_dir,
inout   wire            port_tran_sd,
output  wire            port_tran_sd_dir,
 
///////////////////////////////////////////////////
// cellular psram 0 and 1, two chips (64mbit x2 dual die per chip)

output  wire    [21:16] cram0_a,
inout   wire    [15:0]  cram0_dq,
input   wire            cram0_wait,
output  wire            cram0_clk,
output  wire            cram0_adv_n,
output  wire            cram0_cre,
output  wire            cram0_ce0_n,
output  wire            cram0_ce1_n,
output  wire            cram0_oe_n,
output  wire            cram0_we_n,
output  wire            cram0_ub_n,
output  wire            cram0_lb_n,

output  wire    [21:16] cram1_a,
inout   wire    [15:0]  cram1_dq,
input   wire            cram1_wait,
output  wire            cram1_clk,
output  wire            cram1_adv_n,
output  wire            cram1_cre,
output  wire            cram1_ce0_n,
output  wire            cram1_ce1_n,
output  wire            cram1_oe_n,
output  wire            cram1_we_n,
output  wire            cram1_ub_n,
output  wire            cram1_lb_n,

///////////////////////////////////////////////////
// sdram, 512mbit 16bit

output  wire    [12:0]  dram_a,
output  wire    [1:0]   dram_ba,
inout   wire    [15:0]  dram_dq,
output  wire    [1:0]   dram_dqm,
output  wire            dram_clk,
output  wire            dram_cke,
output  wire            dram_ras_n,
output  wire            dram_cas_n,
output  wire            dram_we_n,

///////////////////////////////////////////////////
// sram, 1mbit 16bit

output  wire    [16:0]  sram_a,
inout   wire    [15:0]  sram_dq,
output  wire            sram_oe_n,
output  wire            sram_we_n,
output  wire            sram_ub_n,
output  wire            sram_lb_n,

///////////////////////////////////////////////////
// vblank driven by dock for sync in a certain mode

input   wire            vblank,

///////////////////////////////////////////////////
// i/o to 6515D breakout usb uart

output  wire            dbg_tx,
input   wire            dbg_rx,

///////////////////////////////////////////////////
// i/o pads near jtag connector user can solder to

output  wire            user1,
input   wire            user2,

///////////////////////////////////////////////////
// RFU internal i2c bus 

inout   wire            aux_sda,
output  wire            aux_scl,

///////////////////////////////////////////////////
// RFU, do not use
output  wire            vpll_feed,


//
// logical connections
//

///////////////////////////////////////////////////
// video, audio output to scaler
output  wire    [23:0]  video_rgb,
output  wire            video_rgb_clock,
output  wire            video_rgb_clock_90,
output  wire            video_de,
output  wire            video_skip,
output  wire            video_vs,
output  wire            video_hs,
    
output  wire            audio_mclk,
input   wire            audio_adc,
output  wire            audio_dac,
output  wire            audio_lrck,

///////////////////////////////////////////////////
// bridge bus connection
// synchronous to clk_74a
output  wire            bridge_endian_little,
input   wire    [31:0]  bridge_addr,
input   wire            bridge_rd,
output  reg     [31:0]  bridge_rd_data,
input   wire            bridge_wr,
input   wire    [31:0]  bridge_wr_data,

///////////////////////////////////////////////////
// controller data
// 
// key bitmap:
//   [0]    dpad_up
//   [1]    dpad_down
//   [2]    dpad_left
//   [3]    dpad_right
//   [4]    face_a
//   [5]    face_b
//   [6]    face_x
//   [7]    face_y
//   [8]    trig_l1
//   [9]    trig_r1
//   [10]   trig_l2
//   [11]   trig_r2
//   [12]   trig_l3
//   [13]   trig_r3
//   [14]   face_select
//   [15]   face_start
//   [31:28] type
// joy values - unsigned
//   [ 7: 0] lstick_x
//   [15: 8] lstick_y
//   [23:16] rstick_x
//   [31:24] rstick_y
// trigger values - unsigned
//   [ 7: 0] ltrig
//   [15: 8] rtrig
//
input   wire    [31:0]  cont1_key,
input   wire    [31:0]  cont2_key,
input   wire    [31:0]  cont3_key,
input   wire    [31:0]  cont4_key,
input   wire    [31:0]  cont1_joy,
input   wire    [31:0]  cont2_joy,
input   wire    [31:0]  cont3_joy,
input   wire    [31:0]  cont4_joy,
input   wire    [15:0]  cont1_trig,
input   wire    [15:0]  cont2_trig,
input   wire    [15:0]  cont3_trig,
input   wire    [15:0]  cont4_trig
    
);

// ============================================================================
// unused hardware
// ============================================================================
// IR: driven by ir_phy below
assign bridge_endian_little = 0;

assign cart_tran_bank3 = 8'hzz;      assign cart_tran_bank3_dir = 1'b0;
assign cart_tran_bank2 = 8'hzz;      assign cart_tran_bank2_dir = 1'b0;
assign cart_tran_bank1 = 8'hzz;      assign cart_tran_bank1_dir = 1'b0;
assign cart_tran_bank0 = 4'hf;       assign cart_tran_bank0_dir = 1'b1;
assign cart_tran_pin30 = 1'b0;       assign cart_tran_pin30_dir = 1'bz;
assign cart_pin30_pwroff_reset = 1'b0;
assign cart_tran_pin31 = 1'bz;       assign cart_tran_pin31_dir = 1'b0;

assign port_tran_so = 1'bz;  assign port_tran_so_dir = 1'b0;
assign port_tran_si = 1'bz;  assign port_tran_si_dir = 1'b0;
assign port_tran_sck = 1'bz; assign port_tran_sck_dir = 1'b0;
assign port_tran_sd = 1'bz;  assign port_tran_sd_dir = 1'b0;

assign cram1_a = 'h0;        assign cram1_dq = {16{1'bZ}};
assign cram1_clk = 0;        assign cram1_adv_n = 1;  assign cram1_cre = 0;
assign cram1_ce0_n = 1;      assign cram1_ce1_n = 1;
assign cram1_oe_n = 1;       assign cram1_we_n = 1;   assign cram1_ub_n = 1;  assign cram1_lb_n = 1;

assign dram_a = 'h0;  assign dram_ba = 'h0;  assign dram_dq = {16{1'bZ}};  assign dram_dqm = 'h0;
assign dram_clk = 'h0; assign dram_cke = 'h0; assign dram_ras_n = 'h1; assign dram_cas_n = 'h1; assign dram_we_n = 'h1;

assign sram_a = 'h0; assign sram_dq = {16{1'bZ}};
assign sram_oe_n = 1; assign sram_we_n = 1; assign sram_ub_n = 1; assign sram_lb_n = 1;

assign dbg_tx = 1'bZ;
assign user1 = 1'bZ;
assign aux_scl = 1'bZ;
assign vpll_feed = 1'bZ;

// ============================================================================
// clocks
// ============================================================================
localparam integer SYS_HZ = 47981710;   // must match mf_pllbase outclk_2
 
wire clk_vid, clk_vid_90, clk_sys;
wire pll_core_locked, pll_core_locked_s;
synch_3 s01(pll_core_locked, pll_core_locked_s, clk_74a);

mf_pllbase mp1 (
    .refclk   ( clk_74a ),
    .rst      ( 0 ),
    .outclk_0 ( clk_vid ),       // 12.288 MHz pixel clock
    .outclk_1 ( clk_vid_90 ),    // 12.288 MHz, 90 degrees
    .outclk_2 ( clk_sys ),       // 48 MHz system clock
    .outclk_3 ( ),
    .outclk_4 ( ),
    .locked   ( pll_core_locked )
);

// ============================================================================
// bridge read mux
// ============================================================================
wire [31:0] cmd_bridge_rd_data;
wire [31:0] mem_bridge_rd_data;
always @(*) begin
    casex (bridge_addr)
        32'b0000_0000_xxxx_xxxx_xxxx_xxxx_xxxx_xxxx: bridge_rd_data <= mem_bridge_rd_data;  // NOR image + savestate
        32'h1000xxxx: bridge_rd_data <= ir_log_q;                             // IR log (.irlog)
        32'hF8xxxxxx: bridge_rd_data <= cmd_bridge_rd_data;
        default:      bridge_rd_data <= 0;
    endcase
end

// ============================================================================
// interact menu settings (clk_74a)
// ============================================================================
reg [3:0] set_model      = 4'd0;     // 0 = auto, 1..8 = model 0..7
reg       set_stay_awake = 1'b0;
reg       set_rtc_sync   = 1'b1;
reg [1:0] set_speed      = 2'd0;     // index: x1 x2 x3 x5
reg [1:0] set_catch      = 2'd3;     // catch-up after wake: off, x10, x30, x60
reg       reset_req      = 1'b0;
reg       set_ir         = 1'b0;
reg [3:0] ir_clr_cnt     = 4'd0;
reg [7:0] reset_cnt      = 8'd0;
always @(posedge clk_74a) begin
    if (reset_cnt != 0) reset_cnt <= reset_cnt - 1'b1;
    if (ir_clr_cnt != 0) ir_clr_cnt <= ir_clr_cnt - 1'b1;
    if (bridge_wr) begin
        case (bridge_addr)
            32'hA0000000: set_model      <= bridge_wr_data[3:0];
            32'hA0000004: set_stay_awake <= bridge_wr_data[0];
            32'hA0000008: set_rtc_sync   <= bridge_wr_data[0];
            32'hA000000C: set_speed      <= bridge_wr_data[1:0];
            32'hA0000014: set_catch      <= bridge_wr_data[1:0];
            32'hA0000010: reset_cnt      <= 8'hFF;     // "Reset" action
            32'hA0000018: set_ir         <= bridge_wr_data[0];
            32'hA000001C: ir_clr_cnt     <= 4'hF;      // "Clear IR Log" action
            default: ;
        endcase
    end
end

wire run_74;

// ============================================================================
// host/target commands
// ============================================================================
wire            reset_n;
wire            status_boot_done  = pll_core_locked_s;
wire            status_setup_done = pll_core_locked_s;
wire            status_running    = reset_n;

wire            dataslot_requestread;
wire    [15:0]  dataslot_requestread_id;
wire            dataslot_requestread_ack = 1;
wire            dataslot_requestread_ok  = 1;
wire            dataslot_requestwrite;
wire    [15:0]  dataslot_requestwrite_id;
wire    [31:0]  dataslot_requestwrite_size;
wire            dataslot_requestwrite_ack = 1;
wire            dataslot_requestwrite_ok  = 1;
wire            dataslot_update;
wire    [15:0]  dataslot_update_id;
wire    [31:0]  dataslot_update_size;
wire            dataslot_allcomplete;

wire    [31:0]  rtc_epoch_seconds;
wire    [31:0]  rtc_date_bcd;
wire    [31:0]  rtc_time_bcd;
wire            rtc_valid;

// Savestates (Memories + sleep/wake). The blob lives in PSRAM bank 1, which the
// bridge sees at 0x00800000.
wire            savestate_supported   = 1;
wire    [31:0]  savestate_addr        = 32'h00800000;
wire    [31:0]  savestate_size        = 32'h00020000;
wire    [31:0]  savestate_maxloadsize = 32'h00020000;
wire            savestate_start;
reg             savestate_start_ack  = 0;
reg             savestate_start_busy = 0;
reg             savestate_start_ok   = 0;
reg             savestate_start_err  = 0;
wire            savestate_load;
reg             savestate_load_ack  = 0;
reg             savestate_load_busy = 0;
reg             savestate_load_ok   = 0;
reg             savestate_load_err  = 0;
wire            osnotify_inmenu;

reg             target_dataslot_read     = 0;
reg             target_dataslot_write    = 0;
reg             target_dataslot_getfile  = 0;
reg             target_dataslot_openfile = 0;
wire            target_dataslot_ack;
wire            target_dataslot_done;
wire    [2:0]   target_dataslot_err;
reg     [15:0]  target_dataslot_id = 0;
reg     [31:0]  target_dataslot_slotoffset = 0;
reg     [31:0]  target_dataslot_bridgeaddr = 0;
reg     [31:0]  target_dataslot_length = 0;
wire    [31:0]  target_buffer_param_struct;
wire    [31:0]  target_buffer_resp_struct;

reg     [9:0]   datatable_addr = 0;
reg             datatable_wren = 0;
reg     [31:0]  datatable_data = 0;
wire    [31:0]  datatable_q;

core_bridge_cmd icb (
    .clk                        ( clk_74a ),
    .reset_n                    ( reset_n ),
    .bridge_endian_little       ( bridge_endian_little ),
    .bridge_addr                ( bridge_addr ),
    .bridge_rd                  ( bridge_rd ),
    .bridge_rd_data             ( cmd_bridge_rd_data ),
    .bridge_wr                  ( bridge_wr ),
    .bridge_wr_data             ( bridge_wr_data ),
    .status_boot_done           ( status_boot_done ),
    .status_setup_done          ( status_setup_done ),
    .status_running             ( status_running ),
    .dataslot_requestread       ( dataslot_requestread ),
    .dataslot_requestread_id    ( dataslot_requestread_id ),
    .dataslot_requestread_ack   ( dataslot_requestread_ack ),
    .dataslot_requestread_ok    ( dataslot_requestread_ok ),
    .dataslot_requestwrite      ( dataslot_requestwrite ),
    .dataslot_requestwrite_id   ( dataslot_requestwrite_id ),
    .dataslot_requestwrite_size ( dataslot_requestwrite_size ),
    .dataslot_requestwrite_ack  ( dataslot_requestwrite_ack ),
    .dataslot_requestwrite_ok   ( dataslot_requestwrite_ok ),
    .dataslot_update            ( dataslot_update ),
    .dataslot_update_id         ( dataslot_update_id ),
    .dataslot_update_size       ( dataslot_update_size ),
    .dataslot_allcomplete       ( dataslot_allcomplete ),
    .rtc_epoch_seconds          ( rtc_epoch_seconds ),
    .rtc_date_bcd               ( rtc_date_bcd ),
    .rtc_time_bcd               ( rtc_time_bcd ),
    .rtc_valid                  ( rtc_valid ),
    .savestate_supported        ( savestate_supported ),
    .savestate_addr             ( savestate_addr ),
    .savestate_size             ( savestate_size ),
    .savestate_maxloadsize      ( savestate_maxloadsize ),
    .savestate_start            ( savestate_start ),
    .savestate_start_ack        ( savestate_start_ack ),
    .savestate_start_busy       ( savestate_start_busy ),
    .savestate_start_ok         ( savestate_start_ok ),
    .savestate_start_err        ( savestate_start_err ),
    .savestate_load             ( savestate_load ),
    .savestate_load_ack         ( savestate_load_ack ),
    .savestate_load_busy        ( savestate_load_busy ),
    .savestate_load_ok          ( savestate_load_ok ),
    .savestate_load_err         ( savestate_load_err ),
    .osnotify_inmenu            ( osnotify_inmenu ),
    .target_dataslot_read       ( target_dataslot_read ),
    .target_dataslot_write      ( target_dataslot_write ),
    .target_dataslot_getfile    ( target_dataslot_getfile ),
    .target_dataslot_openfile   ( target_dataslot_openfile ),
    .target_dataslot_ack        ( target_dataslot_ack ),
    .target_dataslot_done       ( target_dataslot_done ),
    .target_dataslot_err        ( target_dataslot_err ),
    .target_dataslot_id         ( target_dataslot_id ),
    .target_dataslot_slotoffset ( target_dataslot_slotoffset ),
    .target_dataslot_bridgeaddr ( target_dataslot_bridgeaddr ),
    .target_dataslot_length     ( target_dataslot_length ),
    .target_buffer_param_struct ( target_buffer_param_struct ),
    .target_buffer_resp_struct  ( target_buffer_resp_struct ),
    .datatable_addr             ( datatable_addr ),
    .datatable_wren             ( datatable_wren ),
    .datatable_data             ( datatable_data ),
    .datatable_q                ( datatable_q )
);

// ----------------------------------------------------------------------------
// Savestate handshake with APF (clk_74a) <-> SoC (clk_sys) via toggles
// ----------------------------------------------------------------------------
reg        ss_save_tog = 0, ss_load_tog = 0;
wire       ss_done_tog_s;          // from clk_sys
reg        ss_fail_lat = 0;        // from clk_sys (stable when the toggle flips)
reg  [2:0] ss_done_sync = 0;
reg  [1:0] ss_st = 0;
reg        ss_is_ld = 0;
reg  [3:0] ss_cnt = 0;
// A wake restores the state, but the Pocket may reset the core right after
// (e.g. while re-applying settings). The blob stays in PSRAM bank 1, so while
// "armed" every SoC reset release replays the restore.
reg        restore_armed = 0;
reg [29:0] armed_timer = 0;
reg        run_74_d = 0;
always @(posedge clk_74a) begin
    ss_done_sync <= {ss_done_sync[1:0], ss_done_tog_s};
    run_74_d <= run_74;
    if (ss_st == 2'd0 && !savestate_start && savestate_load) begin restore_armed <= 1'b1; armed_timer <= 0; end
    if (restore_armed) begin
        if (run_74 && armed_timer != 30'd742500000) armed_timer <= armed_timer + 1'b1;   // ~10 s running
        if (armed_timer == 30'd742500000) restore_armed <= 1'b0;
        if (run_74 && !run_74_d && !savestate_load) begin
            ss_load_tog <= ~ss_load_tog;          // replay the restore after this reset
            armed_timer <= 0;
        end
    end

    case (ss_st)
    2'd0: begin
        if (savestate_start) begin
            savestate_start_ack <= 1; savestate_start_ok <= 0; savestate_start_err <= 0; savestate_start_busy <= 0;
            savestate_load_ok <= 0; savestate_load_err <= 0;
            ss_is_ld <= 0; ss_cnt <= 4'd7; ss_st <= 2'd1;
            if (run_74) ss_save_tog <= ~ss_save_tog;
        end else if (savestate_load) begin
            savestate_load_ack <= 1; savestate_load_ok <= 0; savestate_load_err <= 0; savestate_load_busy <= 0;
            savestate_start_ok <= 0; savestate_start_err <= 0;
            ss_is_ld <= 1; ss_cnt <= 4'd7; ss_st <= 2'd1;
            ss_load_tog <= ~ss_load_tog;          // kept pending by the SoC until it runs
        end
    end
    2'd1: if (ss_cnt != 0) ss_cnt <= ss_cnt - 1'b1; else begin
        savestate_start_ack <= 0; savestate_load_ack <= 0;
        if (ss_is_ld) savestate_load_busy <= 1; else savestate_start_busy <= 1;
        ss_st <= (run_74 || ss_is_ld) ? 2'd2 : 2'd3;   // a save needs a running core; a load waits
    end
    2'd2: if (ss_done_sync[2] != ss_done_sync[1]) begin
        savestate_start_busy <= 0; savestate_load_busy <= 0;
        if (ss_is_ld) begin savestate_load_ok <= !ss_fail_lat; savestate_load_err <= ss_fail_lat; end
        else          begin savestate_start_ok <= !ss_fail_lat; savestate_start_err <= ss_fail_lat; end
        ss_st <= 2'd0;
    end
    default: begin
        savestate_start_busy <= 0; savestate_load_busy <= 0;
        if (ss_is_ld) savestate_load_err <= 1; else savestate_start_err <= 1;
        ss_st <= 2'd0;
    end
    endcase
end

// ----------------------------------------------------------------------------
// Save slot size. The save is the whole NOR image (like tamaemu's .sav), so
// keep slot index 1's size equal to the size of the ROM loaded in slot index 0.
// That makes APF create the .sav on the first run and write it back on exit.
// ----------------------------------------------------------------------------
reg [2:0]  dt_state = 0;
reg [31:0] rom_file_size = 0;
always @(posedge clk_74a) begin
    datatable_wren <= 1'b0;
    case (dt_state)
        3'd0: begin
            datatable_addr <= 10'd5; datatable_data <= 32'h00010000; datatable_wren <= 1'b1;  // slot index 2: IR log
            dt_state <= 3'd6;
        end
        3'd6: begin datatable_addr <= 10'd1; dt_state <= 3'd1; end   // slot index 0 size
        3'd1, 3'd2, 3'd3: dt_state <= dt_state + 1'b1;               // address + output registers
        3'd7: dt_state <= 3'd0;
        3'd4: begin rom_file_size <= datatable_q; dt_state <= 3'd5; end
        3'd5: begin
            // the save is always the full NOR (4 or 8 MiB), even for short dumps
            if (rom_file_size != 0) begin
                datatable_addr <= 10'd3;                             // slot index 1 size
                datatable_data <= (rom_file_size > 32'h00400000) ? 32'h00800000 : 32'h00400000;
                datatable_wren <= 1'b1;
            end
            dt_state <= 3'd0;
        end
    endcase
end

// ----------------------------------------------------------------------------
// Model auto-detection while the ROM streams in (bytes arrive big-endian,
// file order, MSB first):
//  * family: 4 MiB parts (iD Melody, Plus Color) keep the reset vector at file
//    offset 0, pointing into 0x00C00000; 8 MiB parts keep it at 4 MiB.
//  * 8 MiB parts by resource-name prefix: "t4u_" 4U(+), "idn_" P's,
//    "id2_" iD / iD L (any region).
// ----------------------------------------------------------------------------
reg [95:0] scan_win = 0;
reg        sig_t4u = 1'b0, sig_idn = 1'b0, sig_id2 = 1'b0, fam4 = 1'b0;
integer    sk;
always @(posedge clk_74a) begin
    if (dataslot_requestwrite && dataslot_requestwrite_id == 16'd0) begin
        sig_t4u <= 1'b0; sig_idn <= 1'b0; sig_id2 <= 1'b0; fam4 <= 1'b0;
    end
    if (bridge_wr && bridge_addr[31:23] == 9'd0) begin
        scan_win <= {scan_win[63:0], bridge_wr_data};
        if (bridge_addr[22:0] == 23'd0)   // little-endian reset vector at offset 0
            fam4 <= ({bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]} >= 32'h00C00000) &&
                    ({bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]} <  32'h01000000);
        for (sk = 0; sk <= 8; sk = sk + 1) begin
            if (scan_win[95 - 8*sk -: 32] == 32'h7434755F) sig_t4u <= 1'b1;   // "t4u_"
            if (scan_win[95 - 8*sk -: 32] == 32'h69646E5F) sig_idn <= 1'b1;   // "idn_"
            if (scan_win[95 - 8*sk -: 32] == 32'h6964325F) sig_id2 <= 1'b1;   // "id2_"
        end
    end
end
wire [2:0] auto_model = fam4    ? 3'd3 :     // iD Melody (4 MiB)
                        sig_t4u ? 3'd4 :     // 4U+
                        sig_idn ? 3'd0 :     // P's
                        sig_id2 ? 3'd1 :     // iD L / iD
                                  3'd0;

// ============================================================================
// reset / settings into clk_sys
// ============================================================================
reg loaded = 1'b0;
reg save_loaded = 1'b0;     // a .sav was written over the ROM in this load
reg tail_pending = 1'b0;    // zero the NOR beyond a short ROM file once
wire tail_done_s, tail_done_74;
always @(posedge clk_74a) begin
    if (dataslot_requestwrite) begin
        loaded <= 1'b0;                                 // a (re)load is starting
        if (dataslot_requestwrite_id == 16'd0) save_loaded <= 1'b0;
        if (dataslot_requestwrite_id == 16'd1) save_loaded <= 1'b1;
    end
    if (dataslot_allcomplete && !loaded) begin
        loaded <= 1'b1;
        tail_pending <= !save_loaded;
    end
    if (tail_done_74) tail_pending <= 1'b0;
end
synch_3 s_tail (tail_done_s, tail_done_74, clk_74a);
assign run_74 = reset_n && loaded && (reset_cnt == 0) && pll_core_locked_s;

wire run_s;
synch_3 s_run (run_74, run_s, clk_sys);
reg [2:0] model_s; reg stay_s, rtcsync_s; reg [6:0] speed_s;
reg tail_s1, tail_s2; reg [23:0] fsize_s;
reg [6:0] catch_s; reg [31:0] epoch_s; reg epoch_v1, epoch_v2;

// ---- BCD date/time -> seconds since 2000-01-01 (registered, quasi-static input)
function [7:0] bcd2bin; input [7:0] b; bcd2bin = b[7:4] * 4'd10 + b[3:0]; endfunction
reg  [7:0]  rt_y, rt_mo, rt_d, rt_h, rt_mi, rt_se;
reg  [15:0] rt_days;
reg  [31:0] bcd_secs = 32'd0;
reg  [8:0]  cum_days;
always @(*) begin
    case (rt_mo)
        8'd1: cum_days = 9'd0;    8'd2: cum_days = 9'd31;   8'd3: cum_days = 9'd59;   8'd4: cum_days = 9'd90;
        8'd5: cum_days = 9'd120;  8'd6: cum_days = 9'd151;  8'd7: cum_days = 9'd181;  8'd8: cum_days = 9'd212;
        8'd9: cum_days = 9'd243;  8'd10: cum_days = 9'd273; 8'd11: cum_days = 9'd304; default: cum_days = 9'd334;
    endcase
end
always @(posedge clk_sys) begin
    rt_y  <= bcd2bin(rtc_date_bcd[23:16]);   // two-digit year
    rt_mo <= bcd2bin(rtc_date_bcd[15:8]);
    rt_d  <= bcd2bin(rtc_date_bcd[7:0]);
    rt_h  <= bcd2bin(rtc_time_bcd[23:16]);
    rt_mi <= bcd2bin(rtc_time_bcd[15:8]);
    rt_se <= bcd2bin(rtc_time_bcd[7:0]);
    // days before this year (leap every 4 from 2000) + days before this month + day
    rt_days <= rt_y * 16'd365 + ((rt_y + 8'd3) >> 2) + cum_days +
               ((rt_mo > 8'd2 && rt_y[1:0] == 2'd0) ? 16'd1 : 16'd0) + rt_d - 16'd1;
    bcd_secs <= (rt_d == 8'd0) ? 32'd0 :
                rt_days * 32'd86400 + rt_h * 32'd3600 + rt_mi * 32'd60 + rt_se;
end
reg [2:0] ss_save_sync = 0, ss_load_sync = 0;
reg       ss_done_tog = 0;
wire      ss_done_p, ss_fail_p;
assign    ss_done_tog_s = ss_done_tog;
reg [31:0] date_s, time_s;
reg [15:0] keys_s1, keys_s2;
always @(posedge clk_sys) begin
    // quasi-static: only change while the user is in the menu
    // the model is only taken while the SoC is held in reset (use "Reset" after changing it)
    if (!run_s) model_s <= (set_model == 4'd0) ? auto_model : (set_model[2:0] - 3'd1);
    stay_s <= set_stay_awake; rtcsync_s <= set_rtc_sync && rtc_valid;
    case (set_speed)
        2'd1: speed_s <= 7'd2;   2'd2: speed_s <= 7'd3;   2'd3: speed_s <= 7'd5;   default: speed_s <= 7'd1;
    endcase
    case (set_catch)
        2'd1: catch_s <= 7'd10;  2'd2: catch_s <= 7'd30;  2'd3: catch_s <= 7'd60;  default: catch_s <= 7'd0;
    endcase
    // The Pocket's epoch field can arrive as 0, so derive monotonic seconds from
    // its BCD date/time instead (2000-2099): days*86400 + h*3600 + m*60 + s
    epoch_s <= bcd_secs; epoch_v1 <= rtc_valid && (bcd_secs != 32'd0); epoch_v2 <= epoch_v1;
    ss_save_sync <= {ss_save_sync[1:0], ss_save_tog};
    ss_load_sync <= {ss_load_sync[1:0], ss_load_tog};
    if (ss_done_p) begin ss_fail_lat <= ss_fail_p; ss_done_tog <= ~ss_done_tog; end
    date_s <= rtc_date_bcd; time_s <= rtc_time_bcd;
    tail_s1 <= tail_pending; tail_s2 <= tail_s1;
    fsize_s <= rom_file_size[23:0];
    keys_s1 <= cont1_key[15:0]; keys_s2 <= keys_s1;
end

// Pocket buttons -> A / B / C (tamaemu: Z/left, X/down, C/right)
//   A: Y face button or d-pad left
//   B: B face button, X face button or d-pad down
//   C: A face button or d-pad right
wire btn_a = keys_s2[7] | keys_s2[2];
wire btn_b = keys_s2[5] | keys_s2[6] | keys_s2[1];
wire btn_c = keys_s2[4] | keys_s2[3];

// ============================================================================
// SoC
// ============================================================================
wire        mem_req, mem_we, mem_ack;
wire [21:0] mem_addr;
wire [15:0] mem_wdata, mem_rdata;
wire        mem_bank;
reg  [13:0] fb_raddr;
wire [15:0] fb_q;
wire        catching_up;
wire        ir_tx_strobe, ir_tx_en, ir_rx_en, ir_irda_mode, ir_gpio_tx, ir_rx_valid, ir_gpio_mark, ir_fw_wr;
wire [7:0]  ir_tx_byte, ir_rx_byte, ir_fw_data;
wire [19:0] ir_div;
wire [3:0]  ir_fw_reg;
wire        lcd_visible, lcd_inverted, lcd_bgr, piezo, cpu_stopped;
wire [3:0]  dbg_status;
wire [31:0] dbg_pc;

tama_soc #(.SYS_HZ(SYS_HZ)) soc (
    .clk(clk_sys), .rst(~run_s),
    .model(model_s), .stay_awake(stay_s), .rtc_mult(speed_s), .rtc_sync(rtcsync_s),
    .rtc_date_bcd(date_s), .rtc_time_bcd(time_s),
    .buttons({btn_c, btn_b, btn_a}),
    .tail_fill(tail_s2), .file_size(fsize_s), .tail_done(tail_done_s),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_bank(mem_bank), .mem_wdata(mem_wdata),
    .mem_ack(mem_ack), .mem_rdata(mem_rdata),
    .clk_vid(clk_vid), .vid_addr(fb_raddr), .vid_q(fb_q),
    .ss_save_req(ss_save_sync[2] != ss_save_sync[1]), .ss_load_req(ss_load_sync[2] != ss_load_sync[1]),
    .ss_done(ss_done_p), .ss_fail(ss_fail_p),
    .epoch_in(epoch_s), .epoch_valid(epoch_v2), .catch_mult(catch_s), .catching_up(catching_up),
    .ir_tx_strobe(ir_tx_strobe), .ir_tx_byte(ir_tx_byte), .ir_div(ir_div), .ir_tx_en(ir_tx_en), .ir_rx_en(ir_rx_en), .ir_irda_mode(ir_irda_mode),
    .ir_gpio_tx(ir_gpio_tx), .ir_rx_valid(ir_rx_valid), .ir_rx_byte(ir_rx_byte), .ir_gpio_mark(ir_gpio_mark),
    .ir_fw_wr(ir_fw_wr), .ir_fw_reg(ir_fw_reg), .ir_fw_data(ir_fw_data),
    .lcd_visible(lcd_visible), .lcd_inverted(lcd_inverted), .lcd_bgr(lcd_bgr),
    .piezo(piezo), .cpu_stopped(cpu_stopped), .dbg_status(dbg_status), .dbg_pc(dbg_pc)
);

tama_mem #(.SYS_MHZ(47.98)) mem (
    .clk_74a(clk_74a), .bridge_addr(bridge_addr), .bridge_wr(bridge_wr), .bridge_wr_data(bridge_wr_data),
    .bridge_rd(bridge_rd), .bridge_rd_data(mem_bridge_rd_data),
    .clk_sys(clk_sys), .soc_req(mem_req), .soc_we(mem_we), .soc_addr(mem_addr), .soc_bank(mem_bank), .soc_wdata(mem_wdata),
    .soc_ack(mem_ack), .soc_rdata(mem_rdata),
    .cram_a(cram0_a), .cram_dq(cram0_dq), .cram_wait(cram0_wait), .cram_clk(cram0_clk),
    .cram_adv_n(cram0_adv_n), .cram_cre(cram0_cre), .cram_ce0_n(cram0_ce0_n), .cram_ce1_n(cram0_ce1_n),
    .cram_oe_n(cram0_oe_n), .cram_we_n(cram0_we_n), .cram_ub_n(cram0_ub_n), .cram_lb_n(cram0_lb_n)
);

// ============================================================================
// infrared
// ============================================================================
reg ir_en_s1, ir_en_s2, ir_clr_s1, ir_clr_s2;
always @(posedge clk_sys) begin
    ir_en_s1 <= set_ir; ir_en_s2 <= ir_en_s1;
    ir_clr_s1 <= (ir_clr_cnt != 0); ir_clr_s2 <= ir_clr_s1;
end
wire [31:0] ir_log_q;
ir_phy #(.SYS_HZ(SYS_HZ)) irp (
    .clk(clk_sys), .rst(~run_s), .enable(ir_en_s2 && run_s), .gpio_mode(model_s == 3'd6 || model_s == 3'd7),
    .tx_strobe(ir_tx_strobe), .tx_byte(ir_tx_byte), .baud_div(ir_div), .tx_en(ir_tx_en), .rx_en(ir_rx_en), .irda_mode(ir_irda_mode),
    .rx_valid(ir_rx_valid), .rx_byte(ir_rx_byte),
    .gpio_tx(ir_gpio_tx), .gpio_rx_mark(ir_gpio_mark),
    .fw_wr(ir_fw_wr), .fw_reg(ir_fw_reg), .fw_data(ir_fw_data), .log_clear(ir_clr_s2),
    .ir_rx_pin(port_ir_rx), .ir_tx_led(port_ir_tx),
    .clk_log(clk_74a), .log_addr(bridge_addr[15:2]), .log_q(ir_log_q)
);
assign port_ir_rx_disable = !set_ir;

// ============================================================================
// video: 128x128 panel, 12.288 MHz pixel clock, 400x512 total = 60 Hz
// ============================================================================
// framebuffer lives in the SoC (it is part of the savestate); fb_raddr -> fb_q is one clk_vid

wire vis_v, inv_v, bgr_v;
synch_3 s_vis (lcd_visible,  vis_v, clk_vid);
synch_3 s_inv (lcd_inverted, inv_v, clk_vid);
synch_3 s_bgr (lcd_bgr,      bgr_v, clk_vid);

localparam VID_V_BPORCH = 10'd16, VID_V_ACTIVE = 10'd128, VID_V_TOTAL = 10'd512;
localparam VID_H_BPORCH = 10'd40, VID_H_ACTIVE = 10'd128, VID_H_TOTAL = 10'd400;

reg [9:0]  x_count = 0, y_count = 0;
reg [23:0] vidout_rgb;
reg        vidout_de, vidout_vs, vidout_hs;
reg        de_pre, de_pre2;

wire [9:0] vx = x_count - VID_H_BPORCH;
wire [9:0] vy = y_count - VID_V_BPORCH;
wire       active = (x_count >= VID_H_BPORCH) && (x_count < VID_H_BPORCH + VID_H_ACTIVE) &&
                    (y_count >= VID_V_BPORCH) && (y_count < VID_V_BPORCH + VID_V_ACTIVE);

// RGB565 -> RGB888 with inversion and BGR order (lcd.c lcd_render)
wire [15:0] px  = inv_v ? ~fb_q : fb_q;
wire [7:0]  r8  = {px[15:11], px[15:13]};
wire [7:0]  g8  = {px[10:5],  px[10:9]};
wire [7:0]  b8  = {px[4:0],   px[4:2]};

reg        cu_s1, cu_s2;
always @(posedge clk_vid) begin cu_s1 <= catching_up; cu_s2 <= cu_s1; end
reg [9:0]  vx_d1, vx_d2, vy_d1, vy_d2;

always @(posedge clk_vid) begin
    vidout_de <= 0; vidout_vs <= 0; vidout_hs <= 0; vidout_rgb <= 24'h0;
    vx_d1 <= vx; vx_d2 <= vx_d1; vy_d1 <= vy; vy_d2 <= vy_d1;

    x_count <= x_count + 1'b1;
    if (x_count == VID_H_TOTAL - 1) begin
        x_count <= 0;
        y_count <= (y_count == VID_V_TOTAL - 1) ? 10'd0 : y_count + 1'b1;
    end
    if (x_count == 0 && y_count == 0) vidout_vs <= 1;
    if (x_count == 3) vidout_hs <= 1;

    // two-stage pipeline: address -> RAM -> pixel
    fb_raddr <= {vy[6:0], vx[6:0]};
    de_pre   <= active;
    de_pre2  <= de_pre;
    if (de_pre2) begin
        vidout_de  <= 1;
        // LCD switched off by the game (or not yet on): black
        if (!vis_v) vidout_rgb <= 24'h000000;
        else        vidout_rgb <= bgr_v ? {b8, g8, r8} : {r8, g8, b8};
        // catching up after a wake: blue bar along the top edge
        if (cu_s2 && vy_d2 < 10'd3) vidout_rgb <= 24'h3080FF;
    end
end

assign video_rgb_clock    = clk_vid;
assign video_rgb_clock_90 = clk_vid_90;
assign video_rgb          = vidout_rgb;
assign video_de           = vidout_de;
assign video_skip         = 1'b0;
assign video_vs           = vidout_vs;
assign video_hs           = vidout_hs;

// ============================================================================
// audio: piezo PWM -> 48 kHz samples -> I2S
// ============================================================================
// average the piezo level over each 1/48000 s window, then remove DC
localparam integer AUD_DIV = SYS_HZ / 48000;
reg [10:0] aud_cnt = 0, aud_hi = 0;
reg signed [17:0] aud_x = 0, aud_xp = 0, aud_y = 0;
reg [15:0] aud_sample = 0;
reg        aud_tog = 0;
always @(posedge clk_sys) begin
    aud_hi <= aud_hi + piezo;
    aud_cnt <= aud_cnt + 1'b1;
    if (aud_cnt == AUD_DIV - 1) begin
        aud_cnt <= 0;
        aud_hi  <= {10'd0, piezo};
        aud_x   <= $signed({1'b0, aud_hi, 4'd0}) >>> 1;       // 0 .. ~8000
        aud_xp  <= aud_x;
        aud_y   <= aud_x - aud_xp + aud_y - (aud_y >>> 7);       // DC blocker
        aud_sample <= aud_y[15:0];
        aud_tog <= ~aud_tog;
    end
end

assign audio_mclk = audgen_mclk;
assign audio_dac  = audgen_dac;
assign audio_lrck = audgen_lrck;

reg  [21:0] audgen_accum = 0;
reg         audgen_mclk = 0;
parameter   [20:0] CYCLE_48KHZ = 21'd122880 * 2;
always @(posedge clk_74a) begin
    audgen_accum <= audgen_accum + CYCLE_48KHZ;
    if (audgen_accum >= 21'd742500) begin
        audgen_mclk  <= ~audgen_mclk;
        audgen_accum <= audgen_accum - 21'd742500 + CYCLE_48KHZ;
    end
end

reg  [1:0] aud_mclk_divider = 0;
wire       audgen_sclk = aud_mclk_divider[1] /* synthesis keep */;
always @(posedge audgen_mclk) aud_mclk_divider <= aud_mclk_divider + 1'b1;

reg  [2:0]  aud_tog_s = 0;
reg  [15:0] aud_latched = 0;
reg  [31:0] audgen_sampshift = 0;
reg  [4:0]  audgen_lrck_cnt = 0;
reg         audgen_lrck = 0;
reg         audgen_dac = 0;
always @(negedge audgen_sclk) begin
    aud_tog_s <= {aud_tog_s[1:0], aud_tog};
    if (aud_tog_s[2] != aud_tog_s[1]) aud_latched <= aud_sample;

    audgen_dac       <= audgen_sampshift[31];
    audgen_sampshift <= {audgen_sampshift[30:0], 1'b0};
    audgen_lrck_cnt  <= audgen_lrck_cnt + 1'b1;
    if (audgen_lrck_cnt == 31) begin
        audgen_lrck      <= ~audgen_lrck;
        audgen_sampshift <= {aud_latched, 16'h0};   // same sample on both channels
    end
end

endmodule
