// =============================================================
// npu_coprocessor.sv  – 16×16 MAC + Optimised Wide DMA
// Copyright 2026 - SanDisk Hackathon
//
// Register map (8-bit offset from NPU_BASE = 0x200):
//   0x00  W_BASE      write: weight matrix base address
//   0x04  W_STRIDE    write: bytes per weight row (num_cols)
//   0x08  A_BASE      write: activation vector base address
//   0x0C  SIGNED_ACT  write: 0=uint8, 1=int8 activations
//   0x10  TILE_RS     write: row tile start index
//   0x14  TILE_CS     write: col tile start (write invalidates act cache)
//   0x18  CTRL        write: bit[0]=start
//   0x1C  STATUS      read:  bit[0]=busy
//   0x20  NPU16_OUT[0]  read (int32)
//   ...
//   0x5C  NPU16_OUT[15] read
//   0x60  READY         read (always 1)
// =============================================================
module npu_coprocessor #(
    parameter ADDR_WIDTH = 22
)(
    input  logic        clk,
    input  logic        rst_n,

    input  logic        cpu_write,
    input  logic [7:0]  cpu_byte_off,
    input  logic [31:0] cpu_wdata,
    input  logic        cpu_read,
    input  logic [7:0]  cpu_read_off,
    output logic [31:0] cpu_rdata,

    output logic                   dma_ram_req_o,
    output logic [ADDR_WIDTH-1:0]  dma_ram_addr_o,
    input  logic                   dma_ram_gnt_i,
    input  logic                   dma_ram_rvalid_i,
    input  logic [127:0]           dma_ram_rdata_i    // 128-bit
);

    // MAC inputs — written directly by DMA
    logic signed [7:0]  mac16_w   [0:15][0:15];
    logic        [7:0]  mac16_act [0:15];
    logic               mac16_signed_act;
    logic signed [31:0] mac16_out [0:15];

    logic dma_load_done;
    logic dma_busy;
    logic dma_signed_act;

    npu_dma #(.ADDR_WIDTH(ADDR_WIDTH)) dma_i (
        .clk             (clk),
        .rst_n           (rst_n),
        .cpu_write       (cpu_write && (cpu_byte_off <= 8'h1F)),
        .cpu_off         (cpu_byte_off[4:0]),
        .cpu_wdata       (cpu_wdata),
        .cpu_read        (cpu_read  && (cpu_read_off <= 8'h1F)),
        .cpu_rdata       (),
        .ram_req_o       (dma_ram_req_o),
        .ram_addr_o      (dma_ram_addr_o),
        .ram_gnt_i       (dma_ram_gnt_i),
        .ram_rvalid_i    (dma_ram_rvalid_i),
        .ram_rdata_i     (dma_ram_rdata_i),
        .npu_weights     (mac16_w),
        .npu_activations (mac16_act),
        .npu_signed_act  (dma_signed_act),
        .npu_load_done   (dma_load_done),
        .busy            (dma_busy)
    );

    // Latch signed_act on load_done
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)             mac16_signed_act <= 1'b0;
        else if (dma_load_done) mac16_signed_act <= dma_signed_act;
    end

    mac_array_16x16 mac16_i (
        .signed_act  (mac16_signed_act),
        .weights     (mac16_w),
        .activations (mac16_act),
        .results     (mac16_out)
    );

    // CPU read mux
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cpu_rdata <= 32'h0;
        end else if (cpu_read) begin
            if (cpu_read_off == 8'h1C)
                cpu_rdata <= {31'b0, dma_busy};
            else if (cpu_read_off >= 8'h20 && cpu_read_off <= 8'h5C) begin
                automatic int row = (int'(cpu_read_off) - 8'h20) >> 2;
                cpu_rdata <= mac16_out[row];
            end
            else if (cpu_read_off == 8'h60)
                cpu_rdata <= 32'h1;
            else
                cpu_rdata <= 32'hDEAD_CAFE;
        end
    end

endmodule
