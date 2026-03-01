// =============================================================
// npu_dma.sv  – 128-bit Wide Strided Tiled DMA for NPU-16
// Copyright 2026 - SanDisk Hackathon
//
// Optimisation: 128-bit wide RAM port → 1 read per weight row
// (was 4×32-bit reads). One read for activations too.
// No pipelining — issue one request, wait for rvalid, repeat.
// Simple and correct.
// =============================================================
module npu_dma #(
    parameter ADDR_WIDTH = 22
)(
    input  logic        clk,
    input  logic        rst_n,

    input  logic        cpu_write,
    input  logic [4:0]  cpu_off,
    input  logic [31:0] cpu_wdata,
    input  logic        cpu_read,
    output logic [31:0] cpu_rdata,

    output logic                   ram_req_o,
    output logic [ADDR_WIDTH-1:0]  ram_addr_o,
    input  logic                   ram_gnt_i,
    input  logic                   ram_rvalid_i,
    input  logic [127:0]           ram_rdata_i,

    output logic signed [7:0]  npu_weights     [0:15][0:15],
    output logic        [7:0]  npu_activations [0:15],
    output logic               npu_signed_act,
    output logic               npu_load_done,
    output logic               busy
);

    // ── Config registers ────────────────────────────────────────
    logic [31:0] reg_w_base, reg_w_stride, reg_a_base;
    logic        reg_signed_act;
    logic [31:0] reg_tile_rs, reg_tile_cs;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            reg_w_base     <= '0;
            reg_w_stride   <= '0;
            reg_a_base     <= '0;
            reg_signed_act <= 1'b0;
            reg_tile_rs    <= '0;
            reg_tile_cs    <= '0;
        end else if (cpu_write) begin
            case (cpu_off)
                5'h00: reg_w_base     <= cpu_wdata;
                5'h04: reg_w_stride   <= cpu_wdata;
                5'h08: reg_a_base     <= cpu_wdata;
                5'h0C: reg_signed_act <= cpu_wdata[0];
                5'h10: reg_tile_rs    <= cpu_wdata;
                5'h14: reg_tile_cs    <= cpu_wdata;
                default: ;
            endcase
        end
    end

    always_comb begin
        case (cpu_off)
            5'h1C:   cpu_rdata = {31'b0, busy};
            default: cpu_rdata = 32'hDEAD_BABE;
        endcase
    end

    // ── FSM ─────────────────────────────────────────────────────
    typedef enum logic [1:0] { IDLE, FETCH_A, FETCH_W, DONE } state_t;
    state_t state;

    logic [3:0] row;        // current weight row being fetched (0..15)
    logic       inflight;   // request issued, waiting for rvalid

    logic start;
    assign start = cpu_write && (cpu_off == 5'h18) && cpu_wdata[0];
    assign busy  = (state != IDLE);

    // Weight address for current row — 128-bit aligned (16 bytes = full row)
    logic [31:0] w_row_addr;
    assign w_row_addr = reg_w_base
                      + (reg_tile_rs + {28'b0, row}) * reg_w_stride
                      + reg_tile_cs;

    // Activation address — 128-bit, all 16 bytes in one read
    logic [31:0] a_addr;
    assign a_addr = reg_a_base + reg_tile_cs;

    always_comb begin
        ram_req_o  = 1'b0;
        ram_addr_o = '0;
        if (!inflight) begin
            if (state == FETCH_A) begin
                ram_req_o  = 1'b1;
                ram_addr_o = a_addr[ADDR_WIDTH-1:0];
            end else if (state == FETCH_W) begin
                ram_req_o  = 1'b1;
                ram_addr_o = w_row_addr[ADDR_WIDTH-1:0];
            end
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= IDLE;
            row            <= '0;
            inflight       <= 1'b0;
            npu_load_done  <= 1'b0;
            npu_signed_act <= 1'b0;
            for (int r = 0; r < 16; r++)
                for (int c = 0; c < 16; c++)
                    npu_weights[r][c] <= 8'sh0;
            for (int i = 0; i < 16; i++)
                npu_activations[i] <= 8'h0;
        end else begin
            npu_load_done <= 1'b0;

            case (state)

                IDLE: begin
                    inflight <= 1'b0;
                    if (start) begin
                        row   <= 4'd0;
                        state <= FETCH_A;
                    end
                end

                // One 128-bit read → all 16 activations
                FETCH_A: begin
                    if (ram_req_o && ram_gnt_i)
                        inflight <= 1'b1;
                    if (ram_rvalid_i) begin
                        inflight <= 1'b0;
                        for (int i = 0; i < 16; i++)
                            npu_activations[i] <= ram_rdata_i[i*8 +: 8];
                        row   <= 4'd0;
                        state <= FETCH_W;
                    end
                end

                // 16 rows × one 128-bit read each
                FETCH_W: begin
                    if (ram_req_o && ram_gnt_i)
                        inflight <= 1'b1;
                    if (ram_rvalid_i) begin
                        inflight <= 1'b0;
                        for (int c = 0; c < 16; c++)
                            npu_weights[row][c] <= $signed(ram_rdata_i[c*8 +: 8]);
                        if (row == 4'd15)
                            state <= DONE;
                        else
                            row <= row + 1'b1;
                    end
                end

                DONE: begin
                    npu_load_done  <= 1'b1;
                    npu_signed_act <= reg_signed_act;
                    state          <= IDLE;
                end

            endcase
        end
    end

endmodule
