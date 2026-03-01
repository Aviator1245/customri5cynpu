// =============================================================
// mac_array_16x16.sv  – 16×16 asymmetric combinational MAC array
// Copyright 2026 - SanDisk Hackathon
//
// results[r] = sum_{c=0..15}( weights[r][c] * activations[c] )
//
// weights    : always signed INT8
// activations: signed INT8 when signed_act=1, unsigned UINT8 when signed_act=0
//
// This matches the original 8x8 NPU convention:
//   Layer 1 (pixels):  signed weight × unsigned activation
//   Layer 2 (hidden):  signed weight × signed activation
// =============================================================
module mac_array_16x16 (
    input  logic        signed_act,          // 0=uint8 activations, 1=int8
    input  logic signed [7:0]  weights     [0:15][0:15],
    input  logic        [7:0]  activations [0:15],   // raw bytes; interpreted by signed_act
    output logic signed [31:0] results     [0:15]
);
    always_comb begin
        for (int r = 0; r < 16; r++) begin
            automatic logic signed [31:0] acc = 32'sh0;
            for (int c = 0; c < 16; c++) begin
                automatic logic signed [31:0] w = $signed({{24{weights[r][c][7]}},    weights[r][c]});
                automatic logic signed [31:0] x = signed_act
                    ? $signed({{24{activations[c][7]}}, activations[c]})   // sign-extend
                    :         { 24'h0,                  activations[c]};   // zero-extend
                acc += w * x;
            end
            results[r] = acc;
        end
    end
endmodule
