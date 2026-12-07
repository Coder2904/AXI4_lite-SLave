`default_nettype none

module axi4_lite_regfile #(
    parameter ADDR_WIDTH = 32,
    parameter DATA_WIDTH = 32,
    parameter NUM_REGS   = 16
) (
    input  wire                        aclk,
    input  wire                        aresetn,

    input  wire [ADDR_WIDTH-1:0]       awaddr,
    input  wire                        awvalid,
    output wire                        awready,

    input  wire [DATA_WIDTH-1:0]       wdata,
    input  wire [DATA_WIDTH/8-1:0]     wstrb,
    input  wire                        wvalid,
    output wire                        wready,

    output wire [1:0]                  bresp,
    output wire                        bvalid,
    input  wire                        bready,

    input  wire [ADDR_WIDTH-1:0]       araddr,
    input  wire                        arvalid,
    output wire                        arready,

    output wire [DATA_WIDTH-1:0]       rdata,
    output wire [1:0]                  rresp,
    output wire                        rvalid,
    input  wire                        rready
);

    localparam STRB_W   = DATA_WIDTH / 8;
    localparam ADDR_LSB = $clog2(STRB_W);
    localparam IDX_W    = (NUM_REGS > 1) ? $clog2(NUM_REGS) : 1;

    // ---- shim wires (visible to the testbench for white-box checks) ----
    // Only the word-index bits of shim_addr and the shim_ren strobe are
    // unused by this simple peripheral (the TB probes them hierarchically).
    /* verilator lint_off UNUSEDSIGNAL */
    wire [ADDR_WIDTH-1:0]   shim_addr;
    wire                    shim_ren;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [DATA_WIDTH-1:0]   shim_wdata;
    wire [STRB_W-1:0]       shim_wstrb;
    wire                    shim_wen;
    wire [DATA_WIDTH-1:0]   shim_rdata;

    axi4_lite_slave #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (DATA_WIDTH),
        .NUM_REGS   (NUM_REGS)
    ) u_slave (
        .aclk           (aclk),
        .aresetn        (aresetn),
        .awaddr         (awaddr),
        .awvalid        (awvalid),
        .awready        (awready),
        .wdata          (wdata),
        .wstrb          (wstrb),
        .wvalid         (wvalid),
        .wready         (wready),
        .bresp          (bresp),
        .bvalid         (bvalid),
        .bready         (bready),
        .araddr         (araddr),
        .arvalid        (arvalid),
        .arready        (arready),
        .rdata          (rdata),
        .rresp          (rresp),
        .rvalid         (rvalid),
        .rready         (rready),
        .addr           (shim_addr),
        .wdata_internal (shim_wdata),
        .wstrb_internal (shim_wstrb),
        .wen            (shim_wen),
        .rdata_internal (shim_rdata),
        .ren            (shim_ren)
    );

    // ---- register storage -------------------------------------------------
    reg [DATA_WIDTH-1:0] regs [0:NUM_REGS-1];
    reg [DATA_WIDTH-1:0] merged;
    integer i, b;

    wire [IDX_W-1:0] idx = shim_addr[ADDR_LSB +: IDX_W];

    // Byte-lane merge (combinational): lanes with wstrb=1 take the new byte,
    // lanes with wstrb=0 keep the old byte.
    always @* begin
        merged = regs[idx];
        for (b = 0; b < STRB_W; b = b + 1)
            if (shim_wstrb[b])
                merged[8*b +: 8] = shim_wdata[8*b +: 8];
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            for (i = 0; i < NUM_REGS; i = i + 1)
                regs[i] <= {DATA_WIDTH{1'b0}};
        end else if (shim_wen) begin
            regs[idx] <= merged;
        end
    end

    // Combinational read, as required by the shim contract.
    assign shim_rdata = regs[idx];

endmodule

`default_nettype wire
