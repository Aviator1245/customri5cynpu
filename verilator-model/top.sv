// =============================================================
// Top-level: RI5CY + NPU-16 (16×16 MAC + Wide DMA)
// Copyright 2026 - SanDisk Hackathon
//
// Address Map:
//   0x100        : UART (write only)
//   0x200-0x2FF  : NPU registers
//   0x300        : Cycle counter (read only)
//   else         : RAM
// =============================================================
module top
#(
    parameter INSTR_RDATA_WIDTH = 128,
    parameter ADDR_WIDTH        = 22,
    parameter BOOT_ADDR         = 'h80,
    parameter UART_ADDR         = 'h100,
    parameter NPU_BASE          = 'h200,
    parameter NPU_END           = 'h260,
    parameter CYCLE_ADDR        = 'h300
)
(
    input  logic        clk_i,
    input  logic        rstn_i,
    input  logic [31:0] irq_i,
    input  logic        debug_req_i,
    output logic        debug_gnt_o,
    output logic        debug_rvalid_o,
    input  logic [14:0] debug_addr_i,
    input  logic        debug_we_i,
    input  logic [31:0] debug_wdata_i,
    output logic [31:0] debug_rdata_o,
    output logic        debug_halted_o,
    input  logic        fetch_enable_i,
    output logic        core_busy_o,
    output logic        data_req_o,
    output logic        data_we_o,
    output logic [31:0] data_addr_o,
    output logic [31:0] data_wdata_o
);

    // ── Internal bus ─────────────────────────────────────────
    logic                  instr_req, instr_gnt, instr_rvalid;
    logic [ADDR_WIDTH-1:0] instr_addr;
    logic [127:0]          instr_rdata;

    logic                  data_req, data_gnt, data_rvalid;
    logic [ADDR_WIDTH-1:0] data_addr;
    logic                  data_we;
    logic [31:0]           data_wdata, data_rdata;
    logic [3:0]            data_be;

    // ── Address decode ───────────────────────────────────────
    logic is_uart, is_npu, is_cycle, is_ram;
    assign is_uart  = data_req && data_we  && (data_addr == UART_ADDR);
    assign is_npu   = data_req && ({10'b0,data_addr} >= NPU_BASE)
                               && ({10'b0,data_addr} <  NPU_END);
    assign is_cycle = data_req && (data_addr == CYCLE_ADDR);
    assign is_ram   = data_req && !is_uart && !is_npu && !is_cycle;

    // ── UART ─────────────────────────────────────────────────
    logic uart_rvalid;
    always_ff @(posedge clk_i or negedge rstn_i) begin
        if (!rstn_i) uart_rvalid <= 1'b0;
        else         uart_rvalid <= is_uart;
    end

    // ── Cycle counter ────────────────────────────────────────
    logic [31:0] cycle_ctr;
    logic        cycle_rvalid;
    always_ff @(posedge clk_i or negedge rstn_i) begin
        if (!rstn_i) begin cycle_ctr <= 0; cycle_rvalid <= 0; end
        else begin
            cycle_ctr    <= cycle_ctr + 1;
            cycle_rvalid <= is_cycle;
        end
    end

    // ── NPU ──────────────────────────────────────────────────
    logic        npu_write, npu_read, npu_rvalid;
    logic [31:0] npu_rdata;
    logic [7:0]  npu_off;

    assign npu_off   = data_addr[7:0];
    assign npu_write = is_npu &&  data_we;
    assign npu_read  = is_npu && !data_we;

    always_ff @(posedge clk_i or negedge rstn_i) begin
        if (!rstn_i) npu_rvalid <= 1'b0;
        else         npu_rvalid <= is_npu;
    end

    // DMA wide RAM port (dedicated port C — no arbitration needed)
    logic                  dma_req;
    logic [ADDR_WIDTH-1:0] dma_addr;
    logic                  dma_gnt;
    logic                  dma_rvalid;
    logic [127:0]          dma_rdata;   // 128-bit wide

    npu_coprocessor #(.ADDR_WIDTH(ADDR_WIDTH)) npu_i (
        .clk              (clk_i),
        .rst_n            (rstn_i),
        .cpu_write        (npu_write),
        .cpu_byte_off     (npu_off),
        .cpu_wdata        (data_wdata),
        .cpu_read         (npu_read),
        .cpu_read_off     (npu_off),
        .cpu_rdata        (npu_rdata),
        .dma_ram_req_o    (dma_req),
        .dma_ram_addr_o   (dma_addr),
        .dma_ram_gnt_i    (dma_gnt),
        .dma_ram_rvalid_i (dma_rvalid),
        .dma_ram_rdata_i  (dma_rdata)
    );

    // ── RAM ──────────────────────────────────────────────────
    // CPU data uses port B (32-bit).
    // DMA uses port C (128-bit) — completely independent, no arbiter.
    logic [31:0] ram_rdata_cpu;
    logic        ram_rvalid_cpu;

    ram #(.ADDR_WIDTH(ADDR_WIDTH-2)) ram_i (
        .clk            (clk_i),
        .rst_n          (rstn_i),
        // Port A — instruction fetch
        .instr_req_i    (instr_req),
        .instr_addr_i   (instr_addr),
        .instr_rdata_o  (instr_rdata),
        .instr_rvalid_o (instr_rvalid),
        .instr_gnt_o    (instr_gnt),
        // Port B — CPU data
        .data_req_i     (is_ram),
        .data_addr_i    (data_addr),
        .data_we_i      (data_we),
        .data_be_i      (data_be),
        .data_wdata_i   (data_wdata),
        .data_rdata_o   (ram_rdata_cpu),
        .data_rvalid_o  (ram_rvalid_cpu),
        .data_gnt_o     (),
        // Port C — DMA 128-bit
        .dma_req_i      (dma_req),
        .dma_addr_i     (dma_addr),
        .dma_rdata_o    (dma_rdata),
        .dma_rvalid_o   (dma_rvalid),
        .dma_gnt_o      (dma_gnt)
    );

    // ── CPU bus mux ──────────────────────────────────────────
    assign data_gnt =
        is_uart  ? 1'b1 :
        is_npu   ? 1'b1 :
        is_cycle ? 1'b1 :
        is_ram;

    assign data_rvalid = uart_rvalid | npu_rvalid | cycle_rvalid | ram_rvalid_cpu;

    assign data_rdata =
        npu_rvalid   ? npu_rdata  :
        cycle_rvalid ? cycle_ctr  :
        ram_rdata_cpu;

    // ── Testbench UART observation ───────────────────────────
    assign data_req_o   = is_uart;
    assign data_we_o    = data_we;
    assign data_addr_o  = {10'b0, data_addr};
    assign data_wdata_o = data_wdata;

    // ── RI5CY Core ───────────────────────────────────────────
    riscv_core #(.INSTR_RDATA_WIDTH(INSTR_RDATA_WIDTH)) riscv_core_i (
        .clk_i               (clk_i),
        .rst_ni              (rstn_i),
        .clock_en_i          (1'b1),
        .test_en_i           (1'b1),
        .boot_addr_i         (BOOT_ADDR),
        .core_id_i           (4'h0),
        .cluster_id_i        (6'h0),
        .instr_addr_o        (instr_addr),
        .instr_req_o         (instr_req),
        .instr_rdata_i       (instr_rdata),
        .instr_gnt_i         (instr_gnt),
        .instr_rvalid_i      (instr_rvalid),
        .data_addr_o         (data_addr),
        .data_wdata_o        (data_wdata),
        .data_we_o           (data_we),
        .data_req_o          (data_req),
        .data_be_o           (data_be),
        .data_rdata_i        (data_rdata),
        .data_gnt_i          (data_gnt),
        .data_rvalid_i       (data_rvalid),
        .data_err_i          (1'b0),
        .irq_i               (irq_i),
        .debug_req_i         (debug_req_i),
        .debug_gnt_o         (debug_gnt_o),
        .debug_rvalid_o      (debug_rvalid_o),
        .debug_addr_i        (debug_addr_i),
        .debug_we_i          (debug_we_i),
        .debug_wdata_i       (debug_wdata_i),
        .debug_rdata_o       (debug_rdata_o),
        .debug_halted_o      (debug_halted_o),
        .debug_halt_i        (1'b0),
        .debug_resume_i      (1'b0),
        .fetch_enable_i      (fetch_enable_i),
        .core_busy_o         (core_busy_o),
        .ext_perf_counters_i ()
    );

endmodule
