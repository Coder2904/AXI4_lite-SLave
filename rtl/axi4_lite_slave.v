`timescale 1ns/1ps
`default_nettype none

module axi4_lite_slave #(
    parameter ADDR_WIDTH = 32,
    parameter DATA_WIDTH = 32,
    parameter NUM_REGS   = 16
) (
    input  wire                        aclk,
    input  wire                        aresetn,

    // ---------------- Write address channel (AW) ----------------
    input  wire [ADDR_WIDTH-1:0]       awaddr,
    input  wire                        awvalid,
    output wire                        awready,

    // ---------------- Write data channel (W) --------------------
    input  wire [DATA_WIDTH-1:0]       wdata,
    input  wire [DATA_WIDTH/8-1:0]     wstrb,
    input  wire                        wvalid,
    output wire                        wready,

    // ---------------- Write response channel (B) ----------------
    output reg  [1:0]                  bresp,
    output reg                         bvalid,
    input  wire                        bready,

    // ---------------- Read address channel (AR) -----------------
    input  wire [ADDR_WIDTH-1:0]       araddr,
    input  wire                        arvalid,
    output wire                        arready,

    // ---------------- Read data channel (R) ---------------------
    output reg  [DATA_WIDTH-1:0]       rdata,
    output reg  [1:0]                  rresp,
    output reg                         rvalid,
    input  wire                        rready,

    // ---------------- Internal shim interface -------------------
    output wire [ADDR_WIDTH-1:0]       addr,            // byte address
    output wire [DATA_WIDTH-1:0]       wdata_internal,
    output wire [DATA_WIDTH/8-1:0]     wstrb_internal,  // byte-lane enables
    output wire                        wen,             // 1-cycle write strobe
    input  wire [DATA_WIDTH-1:0]       rdata_internal,  // combinational read data
    output wire                        ren              // 1-cycle read strobe
);

    //--------------------------------------------------------------------------
    // Constants
    //--------------------------------------------------------------------------
    localparam STRB_W   = DATA_WIDTH / 8;
    localparam ADDR_LSB = $clog2(STRB_W);        // 2 for 32-bit data
    localparam [1:0] RESP_OKAY   = 2'b00;
    localparam [1:0] RESP_SLVERR = 2'b10;

    //--------------------------------------------------------------------------
    // Holding registers: one "got it" flag + payload per captured channel
    //--------------------------------------------------------------------------
    reg                    aw_got;      // write address captured, not yet used
    reg                    w_got;       // write data    captured, not yet used
    reg                    ar_got;      // read address  captured, not yet used
    reg [ADDR_WIDTH-1:0]   aw_addr_q;
    reg [ADDR_WIDTH-1:0]   ar_addr_q;
    reg [DATA_WIDTH-1:0]   w_data_q;
    reg [STRB_W-1:0]       w_strb_q;

    //--------------------------------------------------------------------------
    // READY generation - state only, never a function of *VALID.
    // A channel is ready when its holding register is empty and the response
    // for the previous transaction of that direction has been consumed.
    //--------------------------------------------------------------------------
    assign awready = !aw_got && !bvalid;
    assign wready  = !w_got  && !bvalid;
    assign arready = !ar_got && !rvalid;

    wire aw_hs = awvalid && awready;     // handshake = VALID & READY same cycle
    wire w_hs  = wvalid  && wready;
    wire ar_hs = arvalid && arready;

    //--------------------------------------------------------------------------
    // Transaction firing
    //   do_write: both halves captured -> perform the internal write now.
    //   do_read : address captured     -> perform the internal read now,
    //             unless a write is using the shared shim address bus.
    //--------------------------------------------------------------------------
    wire do_write = aw_got && w_got && !bvalid;
    wire do_read  = ar_got && !rvalid && !do_write;

    // Address decode: word index of the access must be inside the register map.
    // (Low ADDR_LSB bits are ignored: sub-word offsets alias to their word.)
    wire wr_addr_ok = (aw_addr_q[ADDR_WIDTH-1:ADDR_LSB] < NUM_REGS);
    wire rd_addr_ok = (ar_addr_q[ADDR_WIDTH-1:ADDR_LSB] < NUM_REGS);

    //--------------------------------------------------------------------------
    // Shim outputs.  Out-of-range accesses are never forwarded (wen/ren low).
    //--------------------------------------------------------------------------
    assign wen            = do_write && wr_addr_ok;
    assign ren            = do_read  && rd_addr_ok;
    assign addr           = do_write ? aw_addr_q : ar_addr_q;
    assign wdata_internal = w_data_q;
    assign wstrb_internal = w_strb_q;

    //--------------------------------------------------------------------------
    // Write path: capture AW, capture W, fire, respond
    //--------------------------------------------------------------------------
    always @(posedge aclk) begin
        if (!aresetn) begin
            aw_got    <= 1'b0;
            w_got     <= 1'b0;
            aw_addr_q <= {ADDR_WIDTH{1'b0}};
            w_data_q  <= {DATA_WIDTH{1'b0}};
            w_strb_q  <= {STRB_W{1'b0}};
            bvalid    <= 1'b0;
            bresp     <= RESP_OKAY;
        end else begin
            // Independent captures: each channel is latched when ITS handshake
            // happens, regardless of what the other channel is doing.
            if (aw_hs) begin
                aw_got    <= 1'b1;
                aw_addr_q <= awaddr;
            end
            if (w_hs) begin
                w_got    <= 1'b1;
                w_data_q <= wdata;
                w_strb_q <= wstrb;
            end

            // Both halves present: consume them and launch the response.
            // (aw_hs/w_hs cannot coincide with this: they need aw_got/w_got = 0.)
            if (do_write) begin
                aw_got <= 1'b0;
                w_got  <= 1'b0;
                bvalid <= 1'b1;
                bresp  <= wr_addr_ok ? RESP_OKAY : RESP_SLVERR;
            end else if (bvalid && bready) begin
                bvalid <= 1'b0;                 // held until BREADY
            end
        end
    end

    //--------------------------------------------------------------------------
    // Read path: capture AR, fire, respond
    //--------------------------------------------------------------------------
    always @(posedge aclk) begin
        if (!aresetn) begin
            ar_got    <= 1'b0;
            ar_addr_q <= {ADDR_WIDTH{1'b0}};
            rvalid    <= 1'b0;
            rresp     <= RESP_OKAY;
            rdata     <= {DATA_WIDTH{1'b0}};
        end else begin
            if (ar_hs) begin
                ar_got    <= 1'b1;
                ar_addr_q <= araddr;
            end

            if (do_read) begin
                ar_got <= 1'b0;
                rvalid <= 1'b1;
                rresp  <= rd_addr_ok ? RESP_OKAY : RESP_SLVERR;
                rdata  <= rd_addr_ok ? rdata_internal : {DATA_WIDTH{1'b0}};
            end else if (rvalid && rready) begin
                rvalid <= 1'b0;                 // held until RREADY
            end
        end
    end

endmodule

`default_nettype wire
