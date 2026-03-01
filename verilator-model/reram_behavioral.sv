// reram_cell_behavioral.sv
// Behavioral model of ReRAM based on Verilog-A Linear Ion Drift
// Original: kerentalis@gmail.com, Technion 2015
// Converted to SystemVerilog behavioral model

module reram_cell_behavioral #(
    // ReRAM physical parameters
    parameter real RON  = 100.0,        // Min resistance (Ω) - LRS
    parameter real ROFF = 200000.0,     // Max resistance (Ω) - HRS  
    parameter real D    = 3.0e-9,       // Thickness (meters)
    parameter real UV   = 1.0e-15,      // Ion mobility
    parameter real DT   = 1.0e-9,       // Time step (1ns)
    parameter int  W_BITS = 16          // Width state precision
)(
    input  logic        clk,
    input  logic        rst_n,
    
    // Electrical interface (quantized to represent analog)
    input  logic [15:0] voltage_in,     // Applied voltage (fixed-point)
    output logic [15:0] current_out,    // Output current (fixed-point)
    
    // State output (for monitoring)
    output logic [15:0] w_state         // Filament width w (0 to D)
);

    //═══════════════════════════════════════════════════════
    // Internal State
    //═══════════════════════════════════════════════════════
    
    // w = filament width (conductive region)
    // Normalized: w_norm = w/D, range [0, 1]
    // Stored as fixed-point: w_norm × 2^16
    logic [W_BITS-1:0] w;           // Current state
    logic [W_BITS-1:0] w_next;      // Next state
    
    //═══════════════════════════════════════════════════════
    // Fixed-Point Parameters (scaled by 2^16)
    //═══════════════════════════════════════════════════════
    
    // Physical constants (pre-calculated)
    // dwdt = (uv × Ron / D) × I
    // Scale factor = UV * RON / D * 2^16
    localparam real DWDT_COEFF = (UV * RON / D) * 65536.0;
    localparam int  DWDT_SCALED = int'(DWDT_COEFF);
    
    //═══════════════════════════════════════════════════════
    // Resistance Calculation
    // R(w) = Ron × (w/D) + Roff × (1 - w/D)
    //      = Ron × w_norm + Roff × (1 - w_norm)
    //═══════════════════════════════════════════════════════
    
    logic [31:0] resistance;  // Current resistance (Ω)
    logic [31:0] current;     // I = V/R (Amps)
    
    always_comb begin
        // w_norm = w / 2^16 (ranges from 0 to 1)
        // R = RON × w_norm + ROFF × (1 - w_norm)
        
        // Fixed-point calculation (avoid division):
        // R_scaled = (RON × w + ROFF × (65536 - w)) / 65536
        
        automatic longint r_temp;
        r_temp = (int'(RON) * w) + (int'(ROFF) * (65536 - w));
        resistance = r_temp >> 16;  // Divide by 2^16
        
        // I = V / R (simplified: V and I are normalized)
        // For digital model, use lookup or approximation
        if (resistance != 0)
            current = (voltage_in * 1000) / resistance;
        else
            current = 32'hFFFFFFFF;  // Max current
    end
    
    //═══════════════════════════════════════════════════════
    // State Update (Linear Ion Drift Model)
    // dw/dt = (uv × Ron / D) × I
    //═══════════════════════════════════════════════════════
    
    always_comb begin
        automatic longint dwdt;
        automatic longint w_delta;
        
        // Convert current to signed for calculation
        automatic int signed current_signed = signed'(current);
        
        // dw/dt = DWDT_SCALED × current
        dwdt = DWDT_SCALED * current_signed;
        
        // Δw = dw/dt × Δt
        // DT is 1ns, pre-scaled into DWDT_SCALED
        w_delta = (dwdt * int'(DT * 1e9)) >> 16;
        
        // w_next = w + Δw
        w_next = w + w_delta[W_BITS-1:0];
        
        // Clamp to valid range [0, 65535]
        if (w_next > 65535)
            w_next = 65535;  // Fully conductive (w = D)
        else if (w_next[W_BITS-1])  // Negative (underflow)
            w_next = 0;      // Fully insulating (w = 0)
    end
    
    //═══════════════════════════════════════════════════════
    // Sequential State Update
    //═══════════════════════════════════════════════════════
    
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w <= 16'h8000;  // Initialize to middle state (w = D/2)
        end else begin
            w <= w_next;
        end
    end
    
    //═══════════════════════════════════════════════════════
    // Outputs
    //═══════════════════════════════════════════════════════
    
    assign w_state = w;
    assign current_out = current[15:0];  // Truncate to 16-bit

endmodule


//═══════════════════════════════════════════════════════════
// Simplified Version for Fast Simulation
//═══════════════════════════════════════════════════════════

module reram_cell_simple #(
    parameter real RON  = 100.0,
    parameter real ROFF = 200000.0
)(
    input  logic       clk,
    input  logic       rst_n,
    
    // Programming interface (discrete)
    input  logic       program_enable,
    input  logic [7:0] target_conductance,  // 0=HRS, 255=LRS
    
    // Compute interface
    input  logic [7:0] voltage_in,
    output logic [7:0] current_out
);

    // State: conductance level (0=insulating, 255=conducting)
    logic [7:0] conductance_state;
    
    // Programming
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            conductance_state <= 8'h00;  // Start insulating
        else if (program_enable)
            conductance_state <= target_conductance;
    end
    
    // Compute: I = V × G
    // G_normalized = conductance_state / 255
    // I = V × G = (voltage_in × conductance_state) / 255
    always_comb begin
        automatic int product = voltage_in * conductance_state;
        current_out = product >> 8;  // Divide by 256 (close to 255)
    end

endmodule


//═══════════════════════════════════════════════════════════
// 8×8 ReRAM Crossbar using Simple Cells
//═══════════════════════════════════════════════════════════

module reram_crossbar_8x8 (
    input  logic       clk,
    input  logic       rst_n,
    
    // Programming interface
    input  logic       prog_enable,
    input  logic [5:0] prog_addr,       // Row×8 + col (0-63)
    input  logic [7:0] prog_data,       // Target conductance
    
    // Compute interface
    input  logic [7:0] voltages [0:7],  // Input voltages
    output logic [15:0] currents [0:7]  // Output currents (summed)
);

    // 64 ReRAM cells
    logic [7:0] cell_conductance [0:7][0:7];
    logic [7:0] cell_current [0:7][0:7];
    
    // Instantiate 64 cells
    genvar r, c;
    generate
        for (r = 0; r < 8; r++) begin : row_gen
            for (c = 0; c < 8; c++) begin : col_gen
                
                // Program enable for this specific cell
                logic this_cell_prog;
                assign this_cell_prog = prog_enable && 
                                        (prog_addr == (r*8 + c));
                
                reram_cell_simple cell_inst (
                    .clk               (clk),
                    .rst_n             (rst_n),
                    .program_enable    (this_cell_prog),
                    .target_conductance(prog_data),
                    .voltage_in        (voltages[c]),
                    .current_out       (cell_current[r][c])
                );
                
            end
        end
    endgenerate
    
    // Sum currents for each row (Kirchhoff's Current Law)
    always_comb begin
        for (int row = 0; row < 8; row++) begin
            automatic int sum = 0;
            for (int col = 0; col < 8; col++) begin
                sum += cell_current[row][col];
            end
            currents[row] = sum[15:0];
        end
    end

endmodule


//═══════════════════════════════════════════════════════════
// Testbench Example
//═══════════════════════════════════════════════════════════

module tb_reram;
    logic clk, rst_n;
    logic [7:0] voltages[0:7];
    logic [15:0] currents[0:7];
    
    // Instantiate crossbar
    reram_crossbar_8x8 dut (
        .clk(clk),
        .rst_n(rst_n),
        .prog_enable(1'b0),
        .prog_addr(6'h0),
        .prog_data(8'h0),
        .voltages(voltages),
        .currents(currents)
    );
    
    // Clock
    initial clk = 0;
    always #5 clk = ~clk;
    
    // Test
    initial begin
        rst_n = 0;
        #20 rst_n = 1;
        
        // Program identity matrix
        for (int i = 0; i < 8; i++) begin
            @(posedge clk);
            dut.prog_enable = 1;
            dut.prog_addr = i*8 + i;     // Diagonal
            dut.prog_data = 8'hFF;       // Max conductance
        end
        
        @(posedge clk);
        dut.prog_enable = 0;
        
        // Apply inputs
        for (int i = 0; i < 8; i++)
            voltages[i] = i + 1;  // [1,2,3,4,5,6,7,8]
        
        #100;
        
        // Check outputs (should equal inputs for identity matrix)
        for (int i = 0; i < 8; i++)
            $display("Current[%0d] = %0d (expected %0d)", 
                     i, currents[i], voltages[i]);
        
        $finish;
    end
    
endmodule
