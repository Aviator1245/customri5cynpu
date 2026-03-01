// Minimal IMC Controller - Just Returns Zeros for Now
// Use this to verify the bus interface works, then add functionality

module imc_controller (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        req,
    input  logic        we,
    input  logic [31:0] addr,
    input  logic [31:0] wdata,
    output logic [31:0] rdata,
    output logic        gnt,
    output logic        rvalid,

    output logic        mem_req,
    output logic [31:0] mem_addr,
    input  logic [31:0] mem_rdata,
    input  logic        mem_rvalid
);

    localparam ADDR_CTRL   = 32'h400;
    localparam ADDR_STATUS = 32'h404;
    localparam ADDR_WADDR  = 32'h408;
    localparam ADDR_IADDR  = 32'h40C;
    localparam ADDR_RESULT = 32'h410;

    logic [31:0] weight_base;
    logic [31:0] input_base;
    logic [31:0] result_regs [0:7];
    logic ready;

    // Always grant immediately
    assign gnt = req;
    
    // Always ready (no computation yet)
    assign ready = 1'b1;
    
    // No memory requests (stubbed out)
    assign mem_req = 1'b0;
    assign mem_addr = 32'h0;

    // Register writes
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            weight_base <= 0;
            input_base <= 0;
            for (int i = 0; i < 8; i++) result_regs[i] <= 0;
        end else if (req && we) begin
            case (addr)
                ADDR_CTRL: begin
                    // Command received - do nothing yet (stub)
                    // Just acknowledge it
                end
                ADDR_WADDR: weight_base <= wdata;
                ADDR_IADDR: input_base  <= wdata;
            endcase
        end
    end

    // Read response
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rvalid <= 0;
        end else begin
            rvalid <= req && !we;
        end
    end

    // Read mux
    always_comb begin
        case (addr)
            ADDR_STATUS: rdata = {31'h0, ready};
            ADDR_WADDR:  rdata = weight_base;
            ADDR_IADDR:  rdata = input_base;
            default: begin
                if (addr >= ADDR_RESULT && addr < ADDR_RESULT + 32) begin
                    automatic int idx = (addr - ADDR_RESULT) >> 2;
                    // Return test pattern for now
                    rdata = (idx < 8) ? (idx * 10 + 10) : 32'h0;
                end else begin
                    rdata = 32'h0;
                end
            end
        endcase
    end

endmodule
