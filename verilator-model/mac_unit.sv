// =============================================================
// mac_unit_16.sv  – Single INT8 MAC unit (shared with 16×16 array)
// Copyright 2026 - SanDisk Hackathon
// =============================================================
module mac_unit_16 (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        enable,
    input  logic        clear,
    input  logic signed [7:0]  weight,
    input  logic signed [7:0]  activation,
    output logic signed [31:0] result
);
    logic signed [15:0] product;
    logic signed [31:0] accumulator;

    always_comb product = weight * activation;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)   accumulator <= 32'sh0;
        else if (clear) accumulator <= 32'sh0;
        else if (enable) accumulator <= accumulator + $signed({{16{product[15]}}, product});
    end

    assign result = accumulator;
endmodule
