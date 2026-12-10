// S1C33 (Epson S1C33E07 "PE" core) multi-cycle CPU
//
// Behavioural translation of tamaemu/src/cpu.c (GPL-3.0, maragotchi), which in
// turn follows GMMan's SLEIGH description of the ISA. This file is therefore
// GPL-3.0 as well.
//
// One "retire" pulse is emitted at the same boundary where tamaemu's
// cpu_step() returns: after ext prefixes + the instruction + (for .d forms)
// its delay slot. The differential testbench in sim/ relies on that.
//
// Bus: single outstanding request. size 0=byte 1=half 2=word, little endian.
// The SoC answers with a one-cycle bus_ack and bus_rdata.

`default_nettype none

module s1c33_cpu (
    input  wire        clk,
    input  wire        rst,            // synchronous, active high
    input  wire [31:0] ttbr_reset,

    output reg         bus_req,
    output reg         bus_we,
    output reg  [1:0]  bus_size,
    output reg  [31:0] bus_addr,
    output reg  [31:0] bus_wdata,
    output reg         bus_ifetch,
    input  wire        bus_ack,
    input  wire [31:0] bus_rdata,

    // instruction port: if_addr is combinational; the memory registers it and
    // answers in the next cycle with if_hit / if_data (misses use the bus)
    output reg  [27:0] if_addr,
    input  wire        if_hit,
    input  wire [15:0] if_data,

    // interrupt controller
    input  wire        irq_pending,    // a vector is pending (flag & enable)
    input  wire [6:0]  irq_vec,
    input  wire [2:0]  irq_level,
    input  wire        mclk_tick,      // for slp auto-wake (20000 MCLK)
    input  wire        step_en,        // instruction budget: never faster than MCLK
    input  wire        step_en2,       // budget for two more instructions (back-to-back issue)
    input  wire        cmu_opt_armed,  // CMU option & 0x3E00 != 0

    // savestates: freeze at an instruction boundary, read / load the whole state
    input  wire        ss_freeze,
    output wire        ss_frozen,
    output wire [784:0] ss_out,
    input  wire        ss_wr,          // write one 16-bit word of the state image
    input  wire [5:0]  ss_widx,
    input  wire [15:0] ss_wdata,

    output reg         halted,
    output reg         stopped,
    output reg         retire,
    output wire [31:0] dbg_pc
);

// ------------------------------------------------------------------ state
reg [31:0] r [0:15];
reg [31:0] sp, alr, ahr, ttbr, idir, dbbr, pc;
reg        f_n, f_z, f_v, f_c, f_ie;
reg [3:0]  il;
reg [31:0] psr_rest;

reg [1:0]  ext_count;
reg [12:0] ext0, ext1;

reg [15:0] ir;
reg [31:0] iaddr;

reg        halt_hard;
reg [14:0] wake_cnt;

// delay slot handling
reg        in_slot;
reg [1:0]  pend_kind;     // 0 none, 1 jump, 2 call, 3 ret
reg [31:0] pend_target;

// micro-sequencing
reg [4:0]  state, ret_state;
reg [31:0] mdata;         // latched read data
reg [4:0]  cnt;           // pushn/popn counter
reg [3:0]  ldst_rd, ldst_rs;
reg [2:0]  ldst_op;
reg        ldst_postinc;
reg [31:0] tmp;
reg [6:0]  vec_lat;
reg [2:0]  lvl_lat;
reg        is_irq;

assign dbg_pc = pc;

localparam S_RESET0  = 5'd0,
           S_FETCH   = 5'd1,
           S_WAIT    = 5'd2,
           S_FETCHED = 5'd3,
           S_EXEC    = 5'd4,
           S_DONE    = 5'd5,
           S_LDWB    = 5'd6,
           S_STDONE  = 5'd7,
           S_BIT     = 5'd8,
           S_PUSHN   = 5'd9,
           S_POPN    = 5'd10,
           S_POPNW   = 5'd11,
           S_RETW    = 5'd12,   // pc <= mdata, done
           S_RETIW1  = 5'd13,   // psr <= mdata, pop pc
           S_POPW    = 5'd14,   // rd <= mdata
           S_POPS2   = 5'd15,   // alr <= mdata, pop ahr
           S_POPSW   = 5'd16,
           S_INTPSR  = 5'd17,   // push psr
           S_INTVEC  = 5'd18,   // read vector
           S_INTGO   = 5'd19,
           S_STOP    = 5'd20,
           S_PUSHS2  = 5'd21,
           S_PENDPUSH= 5'd22,
           S_PENDPOPW= 5'd23,
           S_CALLGO  = 5'd24,   // after push of return addr: pc <= pend
           S_RSTVEC  = 5'd25,
           S_BITW    = 5'd26,
           S_DECODE  = 5'd27;   // instruction from the instruction port

// ------------------------------------------------------------------ helpers
function [31:0] sext8;  input [7:0]  v; sext8  = {{24{v[7]}}, v};  endfunction
function [31:0] sext16; input [15:0] v; sext16 = {{16{v[15]}}, v}; endfunction
function [31:0] sext6;  input [5:0]  v; sext6  = {{26{v[5]}}, v};  endfunction
function [31:0] sext13; input [12:0] v; sext13 = {{19{v[12]}}, v}; endfunction
function [31:0] sext19; input [18:0] v; sext19 = {{13{v[18]}}, v}; endfunction

function [31:0] psr_pack;
    input [31:0] rest; input n, z, v, c, ie; input [3:0] l;
    psr_pack = (rest & ~32'h00000F1F) | {20'd0, l, 3'd0, ie, c, v, z, n};
endfunction

// condition evaluation for op1 4..13
function cond_true;
    input [3:0] op; input n, z, v, c;
    case (op)
        4'd4:  cond_true = !z && (n == v);
        4'd5:  cond_true = (n == v);
        4'd6:  cond_true = (n != v);
        4'd7:  cond_true = z || (n != v);
        4'd8:  cond_true = !z && !c;
        4'd9:  cond_true = !c;
        4'd10: cond_true = c;
        4'd11: cond_true = z || c;
        4'd12: cond_true = z;
        4'd13: cond_true = !z;
        default: cond_true = 1'b1;
    endcase
endfunction

function [31:0] rotr; input [31:0] a; input [4:0] n;
    rotr = (a >> n) | (a << (6'd32 - {1'b0, n}));
endfunction
function [31:0] rotl; input [31:0] a; input [4:0] n;
    rotl = (a << n) | (a >> (6'd32 - {1'b0, n}));
endfunction

// ------------------------------------------------------------------ decode
wire [2:0]  cls   = ir[15:13];
wire [3:0]  rd    = ir[3:0];
wire [3:0]  rs    = ir[7:4];
wire [3:0]  c0op1 = ir[12:9];
wire        c0d   = ir[8];
wire [1:0]  c0cn  = ir[5:4];
wire [2:0]  op1   = ir[12:10];
wire [1:0]  op2   = ir[9:8];
wire [5:0]  imm6  = ir[9:4];
wire [3:0]  imm4  = ir[7:4];

wire [31:0] rdv = r[rd];
wire [31:0] rsv = r[rs];

wire [1:0]  ext_n = ext_count;   // never > 2 here
wire [31:0] ext_imm = (ext_n == 2'd1) ? {19'd0, ext0} : {6'd0, ext0, ext1};

// rel branch target
wire [31:0] br_off = (ext_n == 2'd1) ? ((sext13(ext0) << 9) | {23'd0, ir[7:0], 1'b0}) :
                                       (({19'd0, ext0 & 13'h1ff8} << 19) | ({19'd0, ext1} << 9) | {23'd0, ir[7:0], 1'b0});
wire [31:0] br_s8 = sext8(ir[7:0]);
wire [31:0] br_off0 = {br_s8[30:0], 1'b0};
wire [31:0] br_target = iaddr + ((ext_n == 2'd0) ? br_off0 : br_off);

// class 2 offset
reg  [31:0] sp_off;
always @(*) begin
    if (ext_n == 2'd0) begin
        case (op1)
            3'd0, 3'd1, 3'd5: sp_off = {26'd0, imm6};
            3'd2, 3'd3, 3'd6: sp_off = {25'd0, imm6, 1'b0};
            default:          sp_off = {24'd0, imm6, 2'b0};
        endcase
    end else if (ext_n == 2'd1) sp_off = {13'd0, ext0, imm6};
    else                        sp_off = {ext0, 19'd0} | {13'd0, ext1, imm6};
end

// class 3 immediate
reg  [31:0] c3_imm;
always @(*) begin
    if (ext_n == 2'd0)
        c3_imm = (op1 == 3'd0 || op1 == 3'd1) ? {26'd0, imm6} : sext6(imm6);
    else if (ext_n == 2'd1)
        c3_imm = (op1 == 3'd0 || op1 == 3'd1) ? {13'd0, ext0, imm6} : sext19({ext0, imm6});
    else
        c3_imm = {ext0, 19'd0} | {13'd0, ext1, imm6};
end

// ------------------------------------------------------------------ ALU
reg  [3:0]  alu_op;
reg  [31:0] alu_a, alu_b;
reg  [31:0] alu_r;
reg         alu_n, alu_z, alu_v, alu_c;
reg         alu_setv, alu_setc;

localparam A_ADD=4'd0, A_SUB=4'd1, A_AND=4'd2, A_OR=4'd3, A_XOR=4'd4, A_NOT=4'd5,
           A_SRL=4'd6, A_SL=4'd7, A_SRA=4'd8, A_RR=4'd9, A_RL=4'd10,
           A_ADC=4'd11, A_SBC=4'd12, A_CMP=4'd13;

reg [32:0] t33, t33b;
reg [31:0] dtmp;
always @(*) begin
    alu_r = 32'd0; alu_v = f_v; alu_c = f_c; alu_setv = 1'b0; alu_setc = 1'b0;
    t33 = 33'd0; t33b = 33'd0; dtmp = 32'd0;
    case (alu_op)
        A_ADD: begin
            t33 = {1'b0, alu_a} + {1'b0, alu_b};
            alu_r = t33[31:0];
            alu_c = t33[32];
            alu_v = (~(alu_a[31] ^ alu_b[31])) & (alu_a[31] ^ alu_r[31]);
            alu_setv = 1; alu_setc = 1;
        end
        A_SUB, A_CMP: begin
            alu_r = alu_a - alu_b;
            alu_c = alu_a < alu_b;
            alu_v = (alu_a[31] ^ alu_b[31]) & (alu_a[31] ^ alu_r[31]);
            alu_setv = 1; alu_setc = 1;
        end
        A_ADC: begin
            t33  = {1'b0, alu_a} + {1'b0, alu_b};
            t33b = {1'b0, t33[31:0]} + {32'd0, f_c};
            alu_r = t33b[31:0];
            alu_c = t33[32] | t33b[32];
            alu_v = ((~(alu_a[31] ^ alu_b[31])) & (alu_a[31] ^ t33[31])) ^
                    ((~(t33[31] ^ 1'b0)) & (t33[31] ^ t33b[31]));
            alu_setv = 1; alu_setc = 1;
        end
        A_SBC: begin
            dtmp  = alu_a - alu_b;
            alu_r = dtmp - {31'd0, f_c};
            alu_v = ((alu_a[31] ^ alu_b[31]) & (alu_a[31] ^ dtmp[31])) |
                    ((dtmp[31] ^ 1'b0) & (dtmp[31] ^ alu_r[31]));
            alu_c = (alu_a < alu_b) | (dtmp < {31'd0, f_c});
            alu_setv = 1; alu_setc = 1;
        end
        A_AND: begin alu_r = alu_a & alu_b; alu_v = 0; alu_setv = 1; end
        A_OR:  begin alu_r = alu_a | alu_b; alu_v = 0; alu_setv = 1; end
        A_XOR: begin alu_r = alu_a ^ alu_b; alu_v = 0; alu_setv = 1; end
        A_NOT: begin alu_r = ~alu_b;        alu_v = 0; alu_setv = 1; end
        A_SRL: alu_r = alu_a >> alu_b[4:0];
        A_SL:  alu_r = alu_a << alu_b[4:0];
        A_SRA: alu_r = $signed(alu_a) >>> alu_b[4:0];
        A_RR:  alu_r = (alu_b[4:0] == 5'd0) ? alu_a : rotr(alu_a, alu_b[4:0]);
        A_RL:  alu_r = (alu_b[4:0] == 5'd0) ? alu_a : rotl(alu_a, alu_b[4:0]);
        default: alu_r = 32'd0;
    endcase
    alu_n = alu_r[31];
    alu_z = (alu_r == 32'd0);
end

// combinational ALU operand selection for the current instruction
reg        alu_wb;       // write result to rd
reg        alu_flags;    // update N/Z (+V/C as alu_setv/alu_setc)
reg        alu_use;      // instruction is an ALU op
reg        alu_bad;      // encoding stops the CPU
always @(*) begin
    alu_use = 0; alu_wb = 0; alu_flags = 0; alu_bad = 0;
    alu_op = A_ADD; alu_a = rdv; alu_b = rsv;
    case (cls)
        3'd1: begin
            if (op2 == 2'd3) begin
                alu_use = 1; alu_wb = 1; alu_flags = 1;
                alu_a = rdv; alu_b = {27'd0, 1'b1, imm4};
                case (op1)
                    3'd0: alu_op = A_SRL;
                    3'd1, 3'd3: alu_op = A_SL;
                    3'd2: alu_op = A_SRA;
                    3'd4: alu_op = A_RR;
                    3'd5: alu_op = A_RL;
                    default: alu_bad = 1;
                endcase
            end else if (op2 == 2'd2 && op1 != 3'd3) begin
                alu_use = 1; alu_flags = 1; alu_wb = (op1 != 3'd2);
                if (ext_n != 0) begin alu_a = rsv; alu_b = ext_imm; end
                else            begin alu_a = rdv; alu_b = rsv;     end
                case (op1)
                    3'd0: alu_op = A_ADD;
                    3'd1: alu_op = A_SUB;
                    3'd2: alu_op = A_CMP;
                    3'd4: alu_op = A_AND;
                    3'd5: alu_op = A_OR;
                    3'd6: alu_op = A_XOR;
                    3'd7: begin alu_op = A_NOT; alu_b = rsv; if (ext_n != 0) alu_bad = 1; end
                    default: ;
                endcase
            end
        end
        3'd3: begin
            alu_use = 1; alu_a = rdv; alu_b = c3_imm;
            case (op1)
                3'd0: begin alu_op = A_ADD; alu_wb = 1; alu_flags = 1; end
                3'd1: begin alu_op = A_SUB; alu_wb = 1; alu_flags = 1; end
                3'd2: begin alu_op = A_CMP; alu_flags = 1; end
                3'd3: begin alu_use = 0; end            // ld.w imm handled separately
                3'd4: begin alu_op = A_AND; alu_wb = 1; alu_flags = 1; end
                3'd5: begin alu_op = A_OR;  alu_wb = 1; alu_flags = 1; end
                3'd6: begin alu_op = A_XOR; alu_wb = 1; alu_flags = 1; end
                3'd7: begin alu_op = A_NOT; alu_wb = 1; alu_flags = 1; end
            endcase
        end
        3'd4: begin
            if (op1 >= 3'd2 && !((op1 == 3'd4 || op1 == 3'd6) && op2 == 2'd2)) begin
                alu_use = 1; alu_wb = 1; alu_flags = 1;
                alu_a = rdv; alu_b = (op2 == 2'd0) ? {28'd0, imm4} : rsv;
                case (op1)
                    3'd2: alu_op = A_SRL;
                    3'd3, 3'd5: alu_op = A_SL;
                    3'd4: alu_op = A_SRA;
                    3'd6: alu_op = A_RR;
                    default: alu_op = A_RL;
                endcase
            end
        end
        3'd5: begin
            if (op1 == 3'd6 && op2 == 2'd0) begin
                alu_use = 1; alu_wb = 1; alu_flags = 1; alu_op = A_ADC; alu_a = rdv; alu_b = rsv;
            end else if (op1 == 3'd7 && op2 == 2'd0) begin
                alu_use = 1; alu_wb = 1; alu_flags = 1; alu_op = A_SBC; alu_a = rdv; alu_b = rsv;
            end
        end
        default: ;
    endcase
end

// multiply results
wire signed [31:0] mh_a = $signed(sext16(rdv[15:0]));
wire signed [31:0] mh_b = $signed(sext16(rsv[15:0]));
wire [31:0] mlt_h  = mh_a * mh_b;
wire [31:0] mltu_h = rdv[15:0] * rsv[15:0];
wire signed [63:0] mlt_w  = $signed(rdv) * $signed(rsv);
wire [63:0] mltu_w = rdv * rsv;

// special register read
reg  [31:0] sreg_val;
reg         sreg_ok;
always @(*) begin
    sreg_ok = 1;
    case (rs)
        4'd0:  sreg_val = psr_pack(psr_rest, f_n, f_z, f_v, f_c, f_ie, il);
        4'd1:  sreg_val = sp;
        4'd2:  sreg_val = alr;
        4'd3:  sreg_val = ahr;
        4'd8:  sreg_val = ttbr;
        4'd10: sreg_val = idir;
        4'd11: sreg_val = dbbr;
        4'd15: sreg_val = iaddr;
        default: begin sreg_val = 32'd0; sreg_ok = 0; end
    endcase
end

wire [31:0] cur_psr = psr_pack(psr_rest, f_n, f_z, f_v, f_c, f_ie, il);

// savestate image: r0..r15, sp, alr, ahr, ttbr, idir, dbbr, pc, psr, wake_cnt, halt_hard, halted
assign ss_out = {halted, halt_hard, wake_cnt, cur_psr, pc, dbbr, idir, ttbr, ahr, alr, sp,
                 r[15], r[14], r[13], r[12], r[11], r[10], r[9], r[8],
                 r[7], r[6], r[5], r[4], r[3], r[2], r[1], r[0]};
assign ss_frozen = ss_freeze && (state == S_FETCH) && (ext_count == 2'd0) && !in_slot && !bus_req;

reg [31:0] ld_val_b;      // same extension, from the bus data being acknowledged
always @(*) begin
    case (ldst_op)
        3'd0: ld_val_b = sext8(bus_rdata[7:0]);
        3'd1: ld_val_b = {24'd0, bus_rdata[7:0]};
        3'd2: ld_val_b = sext16(bus_rdata[15:0]);
        3'd3: ld_val_b = {16'd0, bus_rdata[15:0]};
        default: ld_val_b = bus_rdata;
    endcase
end
reg [31:0] ld_val;
always @(*) begin
    case (ldst_op)
        3'd0: ld_val = sext8(mdata[7:0]);
        3'd1: ld_val = {24'd0, mdata[7:0]};
        3'd2: ld_val = sext16(mdata[15:0]);
        3'd3: ld_val = {16'd0, mdata[15:0]};
        default: ld_val = mdata;
    endcase
end

// ------------------------------------------------------------------ instruction port
wire [4:0] c0key   = {c0op1[1:0], c0d, ir[7:6]};
wire       irq_take = irq_pending && f_ie && ({1'b0, irq_level} > il);
// before consuming a new instruction, anything S_FETCH handles takes priority
wire       dec_block = (ext_count == 2'd0) && !in_slot && (ss_freeze || halted || irq_take || !step_en);

// Back-to-back issue: while a "simple" instruction executes, the next halfword
// (requested during its decode) is already on the instruction port. Simple =
// finishes in EXEC, no bus access, no pc redirect, no change to IE/IL/halt.
// Then nothing S_FETCH would do can change at this boundary, so the next
// instruction (or its ext prefix) is taken in the same cycle.
reg [27:0] if_addr_q;                       // address requested last cycle
always @(posedge clk) if_addr_q <= if_addr;
reg        exec_simple;
always @(*) begin
    exec_simple = 1'b0;
    case (cls)
        3'd0: exec_simple = (c0op1 >= 4'd4 && c0op1 != 4'd14 && !c0d) ||            // non-delayed branch, not call
                            (c0op1 <= 4'd3 && c0cn == 2'd0 && c0key == 5'd0) ||       // nop
                            (c0op1 == 4'd0 && c0cn == 2'd1 && ir[8:6] == 3'd7);       // ld.cf
        3'd1: exec_simple = (op2 == 2'd3 && op1 <= 3'd5) ||                           // shift imm
                            (op2 == 2'd2 && !alu_bad && !(op1 == 3'd3 && ext_n != 2'd0)); // ALU / ld.w rd,rs
        3'd3: exec_simple = 1'b1;                                                     // imm ALU / ld.w imm
        3'd4: exec_simple = 1'b1;                                                     // sp adjust, shifts, swap
        3'd5: begin
            case ({op1, op2})
                5'b000_01, 5'b000_10, 5'b001_01, 5'b001_10, 5'b010_01, 5'b010_10,
                5'b011_01, 5'b011_10, 5'b100_01, 5'b101_01: exec_simple = 1'b1;
                5'b001_00: exec_simple = sreg_ok;                                     // ld.w %rd,%ss
                5'b000_00: exec_simple = (rd == 4'd1) || (rd == 4'd2) || (rd == 4'd3) ||
                                         (rd == 4'd8) || (rd == 4'd10) || (rd == 4'd11); // not psr, not pc
                5'b111_11: exec_simple = (ir[7:6] == 2'd0);                           // do.c
                default:   exec_simple = 1'b0;
            endcase
        end
        default: exec_simple = 1'b0;
    endcase
end
// a taken branch / jump writes pc itself in EXEC, even when its target is the
// next instruction, so it never chains
wire exec_jump = (cls == 3'd0 && c0op1 >= 4'd4 && c0op1 != 4'd14 && !c0d &&
                  (c0op1 == 4'd15 || cond_true(c0op1, f_n, f_z, f_v, f_c))) ||
                 (cls == 3'd0 && c0op1 <= 4'd3 && c0cn == 2'd0 && (c0key == 5'd11 || c0key == 5'd26));
wire chain_ok = !in_slot && exec_simple && !exec_jump && if_hit && (if_addr_q == pc[27:0]) &&
                !irq_take && !ss_freeze && !halted && step_en2;
wire chain_ext = chain_ok && (if_data[15:13] == 3'd6);
// delay slot that finishes in EXEC without its own redirect, after a jump.d /
// jr*.d / jpr.d (pend_kind 1) or an untaken jr*.d (pend_kind 0)
wire slot_fast = in_slot && exec_simple && !exec_jump && (pend_kind == 2'd1 || pend_kind == 2'd0);

// A load/store/push (bus access whose acknowledge ends the instruction) never
// touches IE/IL/halt, so when its data arrives the next instruction, already
// requested on the instruction port at pc, can be decoded in the same cycle.
wire wait_finish = (state == S_WAIT) && bus_ack && !in_slot &&
                   (ret_state == S_DONE || ret_state == S_LDWB || ret_state == S_STDONE);
// A store close to pc (self-modifying code) may not be visible yet on the
// instruction port: refetch the next instruction a cycle later instead.
wire smc_near    = bus_we && ((bus_addr[27:3] == pc[27:3]) || (bus_addr[27:3] + 25'd1 == pc[27:3]));
wire fin_dec_ok  = wait_finish && !smc_near && if_hit && (if_addr_q == pc[27:0]) &&
                   !irq_take && !ss_freeze && !halted && step_en2;
// EXEC instructions that write pc without leaving EXEC
wire       exec_pc_sreg = (cls == 3'd5) && (op1 == 3'd0) && (op2 == 2'd0) && (rd == 4'd15);
reg [31:0] pc_next_c;
always @(*) begin
    if (cls == 3'd0 && c0op1 >= 4'd4 && c0op1 != 4'd14 && !c0d && !in_slot &&
        (c0op1 == 4'd15 || cond_true(c0op1, f_n, f_z, f_v, f_c)))
        pc_next_c = br_target;
    else if (cls == 3'd0 && c0op1 <= 4'd3 && c0cn == 2'd0 && c0key == 5'd11)
        pc_next_c = iaddr + rdv;
    else if (cls == 3'd0 && c0op1 <= 4'd3 && c0cn == 2'd0 && c0key == 5'd26)
        pc_next_c = rdv;
    else
        pc_next_c = pc;
end
always @(*) begin
    case (state)
        S_DECODE: if_addr = if_hit ? (pc[27:0] + 28'd2) : pc[27:0];       // next halfword
        S_EXEC:   if_addr = chain_ok ? (pc[27:0] + 28'd2) :
                            slot_fast ? ((pend_kind == 2'd1) ? pend_target[27:0] : pc[27:0]) : pc_next_c[27:0];
        S_WAIT:   if_addr = fin_dec_ok ? (pc[27:0] + 28'd2) : pc[27:0];
        S_RETW:   if_addr = mdata[27:0];          // return address just popped
        S_CALLGO: if_addr = pend_target[27:0];    // call target
        default:  if_addr = pc[27:0];
    endcase
end

// ------------------------------------------------------------------ main FSM
task automatic bus_start;
    input        we;
    input [1:0]  sz;
    input [31:0] a;
    input [31:0] wd;
    input [4:0]  nxt;
    begin
        bus_req   <= 1'b1;
        bus_we    <= we;
        bus_size  <= sz;
        bus_addr  <= a;
        bus_wdata <= wd;
        bus_ifetch<= 1'b0;
        ret_state <= nxt;
        retire    <= 1'b0;
        state     <= S_WAIT;
    end
endtask

task automatic set_psr;
    input [31:0] v;
    begin
        f_n <= v[0]; f_z <= v[1]; f_v <= v[2]; f_c <= v[3]; f_ie <= v[4];
        il  <= v[11:8];
        psr_rest <= v;
    end
endtask

task automatic do_stop;
    begin
        stopped <= 1'b1;
        state   <= S_STOP;
        retire  <= 1'b0;
    end
endtask

integer i;
reg [799:0] ss_tmp;

always @(posedge clk) begin
    retire <= 1'b0;

    if (rst) begin
        for (i = 0; i < 16; i = i + 1) r[i] <= 32'd0;
        sp <= 0; alr <= 0; ahr <= 0; idir <= 0; dbbr <= 0;
        ttbr <= ttbr_reset;
        f_n <= 0; f_z <= 0; f_v <= 0; f_c <= 0; f_ie <= 0; il <= 0; psr_rest <= 0;
        ext_count <= 0; ext0 <= 0; ext1 <= 0;
        halted <= 0; halt_hard <= 0; stopped <= 0;
        in_slot <= 0; pend_kind <= 0;
        bus_req <= 0; bus_we <= 0; bus_size <= 2'd2; bus_ifetch <= 0;
        bus_addr <= 0; bus_wdata <= 0;
        wake_cnt <= 0;
        state <= S_RESET0;
    end else begin
        case (state)

        S_RESET0: bus_start(1'b0, 2'd2, ttbr_reset, 32'd0, S_RSTVEC);
        S_RSTVEC: begin pc <= mdata; state <= S_FETCH; end

        S_WAIT: begin
            if (bus_ack) begin
                bus_req <= 1'b0;
                mdata   <= bus_rdata;
                state   <= ret_state;
                if (ret_state == S_DONE && !in_slot) begin
                    // last bus access of the instruction: retire and fetch (if_addr = pc)
                    retire <= 1'b1;
                    state  <= S_DECODE;
                end
                if (ret_state == S_LDWB && !in_slot) begin
                    // load: write the register now (as S_LDWB would) and fetch
                    r[ldst_rd] <= ld_val_b;
                    if (ldst_postinc) begin
                        case (ldst_op)
                            3'd0, 3'd1: r[ldst_rs] <= ((ldst_rs == ldst_rd) ? ld_val_b : r[ldst_rs]) + 32'd1;
                            3'd2, 3'd3: r[ldst_rs] <= ((ldst_rs == ldst_rd) ? ld_val_b : r[ldst_rs]) + 32'd2;
                            default:    r[ldst_rs] <= ((ldst_rs == ldst_rd) ? ld_val_b : r[ldst_rs]) + 32'd4;
                        endcase
                    end
                    retire <= 1'b1;
                    state  <= S_DECODE;
                end
                if (ret_state == S_STDONE && !in_slot) begin
                    if (ldst_postinc) begin
                        case (ldst_op)
                            3'd5: r[ldst_rs] <= r[ldst_rs] + 32'd1;
                            3'd6: r[ldst_rs] <= r[ldst_rs] + 32'd2;
                            default: r[ldst_rs] <= r[ldst_rs] + 32'd4;
                        endcase
                    end
                    retire <= 1'b1;
                    state  <= S_DECODE;
                end
                if (wait_finish && smc_near) state <= S_FETCH;   // refetch after the write lands
                if (fin_dec_ok) begin
                    // decode the next instruction now (as S_DECODE would)
                    if (if_data[15:13] == 3'd6) begin
                        ext0 <= if_data[12:0]; ext_count <= 2'd1;
                        pc <= {4'd0, pc[27:0]} + 32'd2;
                        state <= S_DECODE;
                    end else begin
                        ir    <= if_data;
                        iaddr <= {4'd0, pc[27:0]};
                        pc    <= {4'd0, pc[27:0]} + 32'd2;
                        state <= S_EXEC;
                    end
                end
                if (ret_state == S_FETCHED) begin
                    // decode the fetched halfword right away (saves a cycle)
                    if (bus_rdata[15:13] == 3'd6) begin
                        if (ext_count == 2'd2) do_stop();
                        else begin
                            if (ext_count == 2'd0) ext0 <= bus_rdata[12:0];
                            else                   ext1 <= bus_rdata[12:0];
                            ext_count <= ext_count + 1'b1;
                            pc <= pc + 32'd2;
                            state <= S_FETCH;
                        end
                    end else begin
                        ir    <= bus_rdata[15:0];
                        iaddr <= pc;
                        pc    <= pc + 32'd2;
                        state <= S_EXEC;
                    end
                end
            end
        end

        // ---------------------------------------------------------- fetch
        S_FETCH: begin
            if (ss_freeze && !in_slot && ext_count == 2'd0) begin
                // held for a savestate
            end else if (!in_slot && ext_count == 2'd0 && halted) begin
                // wake on any enabled+flagged source, or slp auto-wake
                if (mclk_tick && !halt_hard && wake_cnt != 15'd20000)
                    wake_cnt <= wake_cnt + 1'b1;
                if (irq_pending || (!halt_hard && wake_cnt == 15'd20000))
                    halted <= 1'b0;
            end else if (!in_slot && ext_count == 2'd0 &&
                         irq_pending && f_ie && ({1'b0, irq_level} > il)) begin
                vec_lat <= irq_vec;
                lvl_lat <= irq_level;
                is_irq  <= 1'b1;
                bus_start(1'b1, 2'd2, sp - 32'd4, pc, S_INTPSR);
                sp <= sp - 32'd4;
            end else if (step_en || ext_count != 2'd0 || in_slot) begin
                pc    <= {4'd0, pc[27:0]};      // if_addr = pc[27:0] this cycle
                state <= S_DECODE;
            end
        end

        // instruction port answer for the address presented last cycle
        S_DECODE: begin
            if (dec_block) begin
                state <= S_FETCH;               // interrupt / halt / savestate / MCLK budget
            end else if (if_hit) begin
                if (if_data[15:13] == 3'd6) begin
                    if (ext_count == 2'd2) do_stop();
                    else begin
                        if (ext_count == 2'd0) ext0 <= if_data[12:0];
                        else                   ext1 <= if_data[12:0];
                        ext_count <= ext_count + 1'b1;
                        pc <= {4'd0, pc[27:0]} + 32'd2;   // next halfword already requested
                    end
                end else begin
                    ir    <= if_data;
                    iaddr <= {4'd0, pc[27:0]};
                    pc    <= {4'd0, pc[27:0]} + 32'd2;
                    state <= S_EXEC;
                end
            end else begin
                // not in the instruction port (cache miss, flash busy, other memory): use the bus
                bus_req    <= 1'b1;
                bus_we     <= 1'b0;
                bus_size   <= 2'd1;
                bus_addr   <= {4'd0, pc[27:0]};
                bus_ifetch <= 1'b1;
                pc         <= {4'd0, pc[27:0]};
                ret_state  <= S_FETCHED;
                state      <= S_WAIT;
            end
        end

        S_FETCHED: begin
            if (mdata[15:13] == 3'd6) begin
                if (ext_count == 2'd2) do_stop();
                else begin
                    if (ext_count == 2'd0) ext0 <= mdata[12:0];
                    else                   ext1 <= mdata[12:0];
                    ext_count <= ext_count + 1'b1;
                    pc <= pc + 32'd2;
                    state <= S_FETCH;
                end
            end else begin
                ir    <= mdata[15:0];
                iaddr <= pc;
                pc    <= pc + 32'd2;
                state <= S_EXEC;
            end
        end

        // interrupt / int entry: return address already pushed
        S_INTPSR: begin
            bus_start(1'b1, 2'd2, sp - 32'd4, cur_psr, S_INTVEC);
            sp <= sp - 32'd4;
        end
        S_INTVEC: begin
            f_ie <= 1'b0;
            if (is_irq) il <= {1'b0, lvl_lat};
            bus_start(1'b0, 2'd2, ttbr + {23'd0, vec_lat, 2'b00}, 32'd0, S_INTGO);
        end
        S_INTGO: begin
            pc <= mdata;
            if (is_irq) state <= S_FETCH;      // not an instruction retire
            else        state <= S_DONE;       // int imm2 retires
            is_irq <= 1'b0;
        end

        // ---------------------------------------------------------- execute
        S_EXEC: begin
            ext_count <= 2'd0;
            // default: finish now unless a delay slot is pending; overridden below.
            // The next instruction (pc_next_c) is requested on the instruction port now.
            if (in_slot) begin
                if (slot_fast) begin
                    // simple slot: resolve the pending jump (or fall-through) now; the
                    // next instruction (pend_target / pc) is requested this cycle
                    in_slot <= 1'b0; pend_kind <= 2'd0; retire <= 1'b1;
                    if (pend_kind == 2'd1) pc <= pend_target;
                    state <= S_DECODE;
                end else state <= S_DONE;
            end else begin
                retire <= 1'b1;
                if (exec_pc_sreg) state <= S_FETCH;
                else if (chain_ext) begin
                    // next instruction starts with an ext prefix: take it now
                    ext0 <= if_data[12:0]; ext_count <= 2'd1;
                    pc <= {4'd0, pc[27:0]} + 32'd2;
                    state <= S_DECODE;
                end else if (chain_ok) begin
                    ir    <= if_data;
                    iaddr <= {4'd0, pc[27:0]};
                    pc    <= {4'd0, pc[27:0]} + 32'd2;
                    state <= S_EXEC;
                end else state <= S_DECODE;
            end

            if (alu_use && !alu_bad) begin
                if (alu_wb) r[rd] <= alu_r;
                if (alu_flags) begin
                    f_n <= alu_n; f_z <= alu_z;
                    if (alu_setv) f_v <= alu_v;
                    if (alu_setc) f_c <= alu_c;
                end
            end else if (alu_use && alu_bad) begin
                do_stop();
            end else begin
            case (cls)
            // ------------------------------------------------ class 0
            3'd0: begin
                if (c0op1 <= 4'd3) begin
                    if (c0cn == 2'd0) begin
                        case ({c0op1[1:0], c0d, ir[7:6]})
                            5'd0: ; // nop
                            5'd1: begin // slp
                                halted <= 1'b1;
                                halt_hard <= !cmu_opt_armed;
                                wake_cnt <= 0;
                            end
                            5'd2: begin halted <= 1'b1; halt_hard <= 1'b1; end
                            5'd8: begin cnt <= {1'b0, rd}; state <= S_PUSHN; retire <= 1'b0; end
                            5'd9: begin cnt <= 5'd0; state <= S_POPN; retire <= 1'b0; end
                            5'd11: pc <= iaddr + rdv;
                            5'd15: begin pend_kind <= 2'd1; pend_target <= iaddr + rdv;
                                         in_slot <= 1'b1; state <= S_DECODE; retire <= 1'b0;   /* slot requested now */ end
                            5'd16, 5'd17: do_stop();
                            5'd18: begin // int imm2
                                vec_lat <= 7'd12 + {5'd0, ir[1:0]};
                                is_irq  <= 1'b0;
                                bus_start(1'b1, 2'd2, sp - 32'd4, pc, S_INTPSR);
                                sp <= sp - 32'd4;
                            end
                            5'd19: begin // reti
                                bus_start(1'b0, 2'd2, sp, 32'd0, S_RETIW1);
                                sp <= sp + 32'd4;
                            end
                            5'd24: begin // call rd
                                pend_target <= rdv;
                                bus_start(1'b1, 2'd2, sp - 32'd4, pc, S_CALLGO);
                                sp <= sp - 32'd4;
                            end
                            5'd25: begin // ret
                                bus_start(1'b0, 2'd2, sp, 32'd0, S_RETW);
                                sp <= sp + 32'd4;
                            end
                            5'd26: pc <= rdv;
                            5'd28: begin pend_kind <= 2'd2; pend_target <= rdv;
                                         in_slot <= 1'b1; state <= S_DECODE; retire <= 1'b0;   /* slot requested now */ end
                            5'd29: begin pend_kind <= 2'd3; in_slot <= 1'b1; state <= S_DECODE; retire <= 1'b0;   /* slot requested now */ end
                            5'd30: begin pend_kind <= 2'd1; pend_target <= rdv;
                                         in_slot <= 1'b1; state <= S_DECODE; retire <= 1'b0;   /* slot requested now */ end
                            default: do_stop();
                        endcase
                    end else if (c0cn == 2'd1 && c0op1 == 4'd0) begin
                        case (ir[8:6])
                            3'd0: begin // push rd
                                bus_start(1'b1, 2'd2, sp - 32'd4, rdv, S_DONE);
                                sp <= sp - 32'd4;
                            end
                            3'd1: begin // pop rd
                                ldst_rd <= rd;
                                bus_start(1'b0, 2'd2, sp, 32'd0, S_POPW);
                                sp <= sp + 32'd4;
                            end
                            3'd2: begin // pushs
                                if (rd == 4'd2) begin
                                    bus_start(1'b1, 2'd2, sp - 32'd4, alr, S_DONE);
                                    sp <= sp - 32'd4;
                                end else if (rd == 4'd3) begin
                                    bus_start(1'b1, 2'd2, sp - 32'd4, ahr, S_PUSHS2);
                                    sp <= sp - 32'd4;
                                end else do_stop();
                            end
                            3'd3: begin // pops
                                if (rd == 4'd2) begin
                                    ldst_rd <= 4'd0; // flag: single
                                    bus_start(1'b0, 2'd2, sp, 32'd0, S_POPSW);
                                    sp <= sp + 32'd4;
                                end else if (rd == 4'd3) begin
                                    bus_start(1'b0, 2'd2, sp, 32'd0, S_POPS2);
                                    sp <= sp + 32'd4;
                                end else do_stop();
                            end
                            3'd7: begin f_n <= 0; f_z <= 0; f_v <= 0; f_c <= 0; end
                            default: do_stop();
                        endcase
                    end else do_stop();
                end else begin
                    // relative branches
                    if (in_slot) begin
                        // tamaemu ignores a branch placed in a delay slot
                    end else if (c0op1 == 4'd14) begin
                        if (c0d) begin
                            pend_kind <= 2'd2; pend_target <= br_target;
                            in_slot <= 1'b1; state <= S_DECODE; retire <= 1'b0;   /* slot requested now */
                        end else begin
                            pend_target <= br_target;
                            bus_start(1'b1, 2'd2, sp - 32'd4, pc, S_CALLGO);
                            sp <= sp - 32'd4;
                        end
                    end else begin
                        if (c0d) begin
                            pend_kind <= (c0op1 == 4'd15 || cond_true(c0op1, f_n, f_z, f_v, f_c)) ? 2'd1 : 2'd0;
                            pend_target <= br_target;
                            in_slot <= 1'b1; state <= S_DECODE; retire <= 1'b0;   /* slot requested now */
                        end else if (c0op1 == 4'd15 || cond_true(c0op1, f_n, f_z, f_v, f_c))
                            pc <= br_target;
                    end
                end
            end

            // ------------------------------------------------ class 1 memory
            3'd1: begin
                if (op2 == 2'd2 && op1 == 3'd3) begin
                    if (ext_n != 0) do_stop();
                    else r[rd] <= rsv;
                end else if (op2 == 2'd0 || op2 == 2'd1) begin
                    if (op2 == 2'd1 && ext_n != 0) do_stop();
                    else begin
                        ldst_rd <= rd; ldst_rs <= rs; ldst_op <= op1;
                        ldst_postinc <= (op2 == 2'd1);
                        tmp <= rsv + ((ext_n != 0) ? ext_imm : 32'd0);
                        case (op1)
                            3'd0, 3'd1: bus_start(1'b0, 2'd0, rsv + ((ext_n != 0) ? ext_imm : 32'd0), 32'd0, S_LDWB);
                            3'd2, 3'd3: bus_start(1'b0, 2'd1, rsv + ((ext_n != 0) ? ext_imm : 32'd0), 32'd0, S_LDWB);
                            3'd4:       bus_start(1'b0, 2'd2, rsv + ((ext_n != 0) ? ext_imm : 32'd0), 32'd0, S_LDWB);
                            3'd5:       bus_start(1'b1, 2'd0, rsv + ((ext_n != 0) ? ext_imm : 32'd0), rdv, S_STDONE);
                            3'd6:       bus_start(1'b1, 2'd1, rsv + ((ext_n != 0) ? ext_imm : 32'd0), rdv, S_STDONE);
                            default:    bus_start(1'b1, 2'd2, rsv + ((ext_n != 0) ? ext_imm : 32'd0), rdv, S_STDONE);
                        endcase
                    end
                end
            end

            // ------------------------------------------------ class 2 sp-relative
            3'd2: begin
                ldst_rd <= rd; ldst_rs <= rs; ldst_op <= op1; ldst_postinc <= 1'b0;
                case (op1)
                    3'd0, 3'd1: bus_start(1'b0, 2'd0, sp + sp_off, 32'd0, S_LDWB);
                    3'd2, 3'd3: bus_start(1'b0, 2'd1, sp + sp_off, 32'd0, S_LDWB);
                    3'd4:       bus_start(1'b0, 2'd2, sp + sp_off, 32'd0, S_LDWB);
                    3'd5:       bus_start(1'b1, 2'd0, sp + sp_off, rdv, S_DONE);
                    3'd6:       bus_start(1'b1, 2'd1, sp + sp_off, rdv, S_DONE);
                    default:    bus_start(1'b1, 2'd2, sp + sp_off, rdv, S_DONE);
                endcase
            end

            // ------------------------------------------------ class 3: only ld.w imm reaches here
            3'd3: r[rd] <= c3_imm;

            // ------------------------------------------------ class 4
            3'd4: begin
                if (op1 == 3'd0)      sp <= sp + {20'd0, ir[9:0], 2'b00};
                else if (op1 == 3'd1) sp <= sp - {20'd0, ir[9:0], 2'b00};
                else if (op1 == 3'd4) r[rd] <= {rsv[7:0], rsv[15:8], rsv[23:16], rsv[31:24]}; // swap
                else                  r[rd] <= {rsv[23:16], rsv[31:24], rsv[7:0], rsv[15:8]}; // swaph
            end

            // ------------------------------------------------ class 5
            3'd5: begin
                case ({op1, op2})
                    5'b000_00: begin // ld.w %sd,%rs
                        case (rd)
                            4'd0:  set_psr(rsv);
                            4'd1:  sp   <= rsv;
                            4'd2:  alr  <= rsv;
                            4'd3:  ahr  <= rsv;
                            4'd8:  ttbr <= rsv;
                            4'd10: idir <= rsv;
                            4'd11: dbbr <= rsv;
                            4'd15: pc   <= rsv;
                            default: do_stop();
                        endcase
                    end
                    5'b000_01: r[rd] <= sext8(rsv[7:0]);
                    5'b000_10: alr <= mlt_h;
                    5'b001_00: begin if (sreg_ok) r[rd] <= sreg_val; else do_stop(); end
                    5'b001_01: r[rd] <= {24'd0, rsv[7:0]};
                    5'b001_10: alr <= mltu_h;
                    5'b010_00, 5'b011_00, 5'b100_00, 5'b101_00: begin
                        ldst_op <= op1;
                        tmp <= rsv + ((ext_n != 0) ? ext_imm : 32'd0);
                        bus_start(1'b0, 2'd0, rsv + ((ext_n != 0) ? ext_imm : 32'd0), 32'd0, S_BIT);
                    end
                    5'b010_01: r[rd] <= sext16(rsv[15:0]);
                    5'b010_10: begin alr <= mlt_w[31:0]; ahr <= mlt_w[63:32]; end
                    5'b011_01: r[rd] <= {16'd0, rsv[15:0]};
                    5'b011_10: begin alr <= mltu_w[31:0]; ahr <= mltu_w[63:32]; end
                    5'b100_01, 5'b101_01: ; // ld.c: no coprocessor
                    5'b111_11: begin
                        case (ir[7:6])
                            2'd0: ; // do.c ignored
                            2'd1, 2'd2: begin
                                case (ir[4:0])
                                    5'd0: f_n  <= (ir[7:6] == 2'd1);
                                    5'd1: f_z  <= (ir[7:6] == 2'd1);
                                    5'd2: f_v  <= (ir[7:6] == 2'd1);
                                    5'd3: f_c  <= (ir[7:6] == 2'd1);
                                    5'd4: f_ie <= (ir[7:6] == 2'd1);
                                    default: ;
                                endcase
                            end
                            default: do_stop();
                        endcase
                    end
                    default: do_stop();
                endcase
            end

            default: do_stop();
            endcase
            end
        end

        // ---------------------------------------------------------- memory continuations
        S_LDWB: begin
            r[ldst_rd] <= ld_val;
            if (ldst_postinc) begin
                // C order: rd is written first, then rs += size
                case (ldst_op)
                    3'd0, 3'd1: r[ldst_rs] <= ((ldst_rs == ldst_rd) ? ld_val : r[ldst_rs]) + 32'd1;
                    3'd2, 3'd3: r[ldst_rs] <= ((ldst_rs == ldst_rd) ? ld_val : r[ldst_rs]) + 32'd2;
                    default:    r[ldst_rs] <= ((ldst_rs == ldst_rd) ? ld_val : r[ldst_rs]) + 32'd4;
                endcase
            end
            if (in_slot) state <= S_DONE;
            else begin retire <= 1'b1; state <= S_DECODE; end
        end
        S_STDONE: begin
            if (ldst_postinc) begin
                case (ldst_op)
                    3'd5: r[ldst_rs] <= r[ldst_rs] + 32'd1;
                    3'd6: r[ldst_rs] <= r[ldst_rs] + 32'd2;
                    default: r[ldst_rs] <= r[ldst_rs] + 32'd4;
                endcase
            end
            if (in_slot) state <= S_DONE;
            else begin retire <= 1'b1; state <= S_DECODE; end
        end

        S_BIT: begin
            case (ldst_op)
                3'd2: begin f_z <= ~mdata[ir[2:0]]; state <= S_DONE; end
                3'd3: bus_start(1'b1, 2'd0, tmp, {24'd0, mdata[7:0] & ~(8'd1 << ir[2:0])}, S_DONE);
                3'd4: bus_start(1'b1, 2'd0, tmp, {24'd0, mdata[7:0] |  (8'd1 << ir[2:0])}, S_DONE);
                default: bus_start(1'b1, 2'd0, tmp, {24'd0, mdata[7:0] ^ (8'd1 << ir[2:0])}, S_DONE);
            endcase
        end

        S_PUSHN: begin
            bus_start(1'b1, 2'd2, sp - 32'd4, r[cnt[3:0]], (cnt == 5'd0) ? S_DONE : S_PUSHN);
            sp <= sp - 32'd4;
            cnt <= cnt - 1'b1;
        end
        S_POPN: begin
            bus_start(1'b0, 2'd2, sp, 32'd0, S_POPNW);
            sp <= sp + 32'd4;
        end
        S_POPNW: begin
            r[cnt[3:0]] <= mdata;
            if (cnt[3:0] == rd) state <= S_DONE;
            else begin cnt <= cnt + 1'b1; state <= S_POPN; end
        end

        S_POPW:  begin r[ldst_rd] <= mdata; state <= S_DONE; end
        S_POPSW: begin alr <= mdata; state <= S_DONE; end
        S_POPS2: begin
            alr <= mdata;
            bus_start(1'b0, 2'd2, sp, 32'd0, S_POPW);
            sp <= sp + 32'd4;
            ldst_rd <= 4'd0;
            // reuse S_POPW path but targeting ahr:
            ret_state <= S_PENDPOPW;
        end
        S_PENDPOPW: begin ahr <= mdata; state <= S_DONE; end
        S_PUSHS2: begin
            bus_start(1'b1, 2'd2, sp - 32'd4, alr, S_DONE);
            sp <= sp - 32'd4;
        end

        S_RETW: begin
            pc <= mdata;
            if (in_slot) state <= S_DONE;
            else begin retire <= 1'b1; state <= S_DECODE; end   // if_addr = mdata this cycle
        end
        S_RETIW1: begin
            set_psr(mdata);
            bus_start(1'b0, 2'd2, sp, 32'd0, S_RETW);
            sp <= sp + 32'd4;
        end
        S_CALLGO: begin
            pc <= pend_target;
            if (in_slot) state <= S_DONE;
            else begin retire <= 1'b1; state <= S_DECODE; end   // if_addr = pend_target this cycle
        end

        // ---------------------------------------------------------- finish
        S_DONE: begin
            if (in_slot) begin
                in_slot <= 1'b0;
                case (pend_kind)
                    2'd1: begin pc <= pend_target; retire <= 1'b1; state <= S_FETCH; end
                    2'd2: begin
                        bus_start(1'b1, 2'd2, sp - 32'd4, pc, S_CALLGO);
                        sp <= sp - 32'd4;
                    end
                    2'd3: begin
                        bus_start(1'b0, 2'd2, sp, 32'd0, S_RETW);
                        sp <= sp + 32'd4;
                    end
                    default: begin retire <= 1'b1; state <= S_FETCH; end
                endcase
                pend_kind <= 2'd0;
            end else begin
                retire <= 1'b1;
                state  <= S_DECODE;            // if_addr = pc[27:0] this cycle
            end
        end

        S_STOP: ;  // CPU halted on an unsupported encoding (tamaemu "stop")

        default: state <= S_FETCH;
        endcase

        if (ss_wr) begin
            ss_tmp = {15'd0, ss_out};
            ss_tmp[ss_widx*16 +: 16] = ss_wdata;
            for (i = 0; i < 16; i = i + 1) r[i] <= ss_tmp[i*32 +: 32];
            sp   <= ss_tmp[543:512]; alr  <= ss_tmp[575:544]; ahr <= ss_tmp[607:576];
            ttbr <= ss_tmp[639:608]; idir <= ss_tmp[671:640]; dbbr <= ss_tmp[703:672];
            pc   <= ss_tmp[735:704];
            set_psr(ss_tmp[767:736]);
            wake_cnt  <= ss_tmp[782:768];
            halt_hard <= ss_tmp[783];
            halted    <= ss_tmp[784];
            stopped <= 1'b0; in_slot <= 1'b0; pend_kind <= 2'd0; ext_count <= 2'd0;
            bus_req <= 1'b0; retire <= 1'b0;
            state <= S_FETCH;
        end
    end
end

endmodule

`default_nettype wire
