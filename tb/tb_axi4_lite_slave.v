`timescale 1ns/1ps

module tb_axi4_lite_slave;

    //--------------------------------------------------------------------------
    // Parameters (override with iverilog -P, see Makefile "sim64")
    //--------------------------------------------------------------------------
    parameter ADDR_WIDTH = 32;
    parameter DATA_WIDTH = 32;
    parameter NUM_REGS   = 16;
    parameter NUM_RANDOM = 400;

    localparam STRB_W   = DATA_WIDTH / 8;
    localparam ADDR_LSB = $clog2(STRB_W);
    localparam IDX_BITS = ((ADDR_WIDTH - ADDR_LSB) > 30) ? 30 : (ADDR_WIDTH - ADDR_LSB);
    localparam SPAN     = (1 << IDX_BITS) - NUM_REGS;      // # of invalid word indices
    localparam [1:0] OKAY   = 2'b00;
    localparam [1:0] SLVERR = 2'b10;
    localparam [STRB_W-1:0] ALL_ONES = {STRB_W{1'b1}};

    //--------------------------------------------------------------------------
    // Clock / reset / DUT
    //--------------------------------------------------------------------------
    reg aclk;
    reg aresetn;
    initial aclk = 1'b0;
    always #5 aclk = ~aclk;                       // 100 MHz

    reg  [ADDR_WIDTH-1:0]   awaddr;
    reg                     awvalid;
    wire                    awready;
    reg  [DATA_WIDTH-1:0]   wdata;
    reg  [STRB_W-1:0]       wstrb;
    reg                     wvalid;
    wire                    wready;
    wire [1:0]              bresp;
    wire                    bvalid;
    reg                     bready;
    reg  [ADDR_WIDTH-1:0]   araddr;
    reg                     arvalid;
    wire                    arready;
    wire [DATA_WIDTH-1:0]   rdata;
    wire [1:0]              rresp;
    wire                    rvalid;
    reg                     rready;

    axi4_lite_regfile #(
        .ADDR_WIDTH(ADDR_WIDTH), .DATA_WIDTH(DATA_WIDTH), .NUM_REGS(NUM_REGS)
    ) dut (
        .aclk(aclk), .aresetn(aresetn),
        .awaddr(awaddr), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready),
        .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready)
    );

    // White-box probes of the shim side (used by monitor/coverage only)
    wire                  shim_wen  = dut.shim_wen;
    wire                  shim_ren  = dut.shim_ren;
    wire [ADDR_WIDTH-1:0] shim_addr = dut.shim_addr;

    //--------------------------------------------------------------------------
    // Utilities: random numbers, checker, address helpers
    //--------------------------------------------------------------------------
    integer seed;
    integer errors;
    integer checks;
    integer test_err0;

    function integer rnd_n;                       // uniform 0 .. n-1
        input integer n;
        begin
            rnd_n = $unsigned($random(seed)) % n;
        end
    endfunction

    function [DATA_WIDTH-1:0] rnd_data;
        input dummy;
        reg [127:0] t;
        begin
            t = {$random(seed), $random(seed), $random(seed), $random(seed)};
            rnd_data = t[DATA_WIDTH-1:0];
        end
    endfunction

    function [ADDR_WIDTH-1:0] garb_addr;          // junk to drive on idle buses
        input dummy;
        reg [63:0] t;
        begin
            t = {$random(seed), $random(seed)};
            garb_addr = t[ADDR_WIDTH-1:0];
        end
    endfunction

    function [ADDR_WIDTH-1:0] reg_addr;           // byte address of register i
        input integer i;
        begin
            reg_addr = (i << ADDR_LSB);
        end
    endfunction

    function [ADDR_WIDTH-1:0] ra;                 // directed-test register k, wrapped into the map
        input integer k;                          // (keeps the tests valid for any NUM_REGS >= 1)
        begin
            ra = ((k % NUM_REGS) << ADDR_LSB);
        end
    endfunction

    function exp_ok;                              // is this byte address inside the map?
        input [ADDR_WIDTH-1:0] a;
        begin
            exp_ok = ((a >> ADDR_LSB) < NUM_REGS);
        end
    endfunction

    function [ADDR_WIDTH-1:0] pick_addr;          // random address, ~15% out of range
        input dummy;
        integer k;
        reg [ADDR_WIDTH-1:0] t;
        begin
            k = rnd_n(100);
            if (k < 85)      t = (rnd_n(NUM_REGS) << ADDR_LSB) + rnd_n(STRB_W);
            else if (k < 92) t = ((NUM_REGS + rnd_n(4)) << ADDR_LSB);
            else if (k < 97) t = ((NUM_REGS + rnd_n(SPAN)) << ADDR_LSB) + rnd_n(STRB_W);
            else             t = {ADDR_WIDTH{1'b1}} - rnd_n(8);
            pick_addr = t;
        end
    endfunction

    task check;
        input        cond;
        input [8*80-1:0] msg;
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                $display("[%0t] FAIL: %0s", $time, msg);
            end
        end
    endtask

    task check_eq;                                // same, but prints got/expected
        input [127:0] got;
        input [127:0] expd;
        input [8*80-1:0] msg;
        begin
            checks = checks + 1;
            if (got !== expd) begin
                errors = errors + 1;
                $display("[%0t] FAIL: %0s  (got %h, expected %h)", $time, msg, got, expd);
            end
        end
    endtask

    //--------------------------------------------------------------------------
    // Shadow model (scoreboard reference)
    //--------------------------------------------------------------------------
    reg [DATA_WIDTH-1:0] model [0:NUM_REGS-1];

    task automatic model_write;
        input [ADDR_WIDTH-1:0] a;
        input [DATA_WIDTH-1:0] d;
        input [STRB_W-1:0]     s;
        reg   [DATA_WIDTH-1:0] t;
        integer k, ix;
        begin
            if (exp_ok(a)) begin
                ix = a >> ADDR_LSB;
                t  = model[ix];
                for (k = 0; k < STRB_W; k = k + 1)
                    if (s[k]) t[8*k +: 8] = d[8*k +: 8];
                model[ix] = t;
            end
        end
    endtask

    function [DATA_WIDTH-1:0] model_read;
        input [ADDR_WIDTH-1:0] a;
        integer ix;
        begin
            ix = a >> ADDR_LSB;
            model_read = model[ix];
        end
    endfunction

    //--------------------------------------------------------------------------
    // Master BFM.  Rules followed (AXI): drive on the clock edge (non-blocking),
    // keep VALID+payload stable until READY, deassert only after the handshake.
    // Idle payload buses are filled with junk so a slave that samples without
    // VALID gets caught.  Back-to-back calls keep VALID high (last NBA wins).
    //--------------------------------------------------------------------------
    task automatic aw_send;
        input [ADDR_WIDTH-1:0] a;
        input integer          dly;
        begin
            repeat (dly) @(posedge aclk);
            awaddr  <= a;
            awvalid <= 1'b1;
            @(posedge aclk);
            while (!awready) @(posedge aclk);     // handshake happened at this edge
            awvalid <= 1'b0;
            awaddr  <= garb_addr(0);
        end
    endtask

    task automatic w_send;
        input [DATA_WIDTH-1:0] d;
        input [STRB_W-1:0]     s;
        input integer          dly;
        begin
            repeat (dly) @(posedge aclk);
            wdata  <= d;
            wstrb  <= s;
            wvalid <= 1'b1;
            @(posedge aclk);
            while (!wready) @(posedge aclk);
            wvalid <= 1'b0;
            wdata  <= rnd_data(0);
            wstrb  <= rnd_data(0);
        end
    endtask

    task automatic ar_send;
        input [ADDR_WIDTH-1:0] a;
        input integer          dly;
        begin
            repeat (dly) @(posedge aclk);
            araddr  <= a;
            arvalid <= 1'b1;
            @(posedge aclk);
            while (!arready) @(posedge aclk);
            arvalid <= 1'b0;
            araddr  <= garb_addr(0);
        end
    endtask

    // B channel receivers --------------------------------------------------
    // mode 0: wait for BVALID, hold BREADY low `dly` more cycles, then accept
    task automatic b_recv;
        input  integer dly;
        output [1:0]   resp;
        begin
            bready <= 1'b0;
            @(posedge aclk);
            while (!bvalid) @(posedge aclk);
            repeat (dly) @(posedge aclk);
            bready <= 1'b1;
            @(posedge aclk);
            resp = bresp;
            bready <= 1'b0;
        end
    endtask

    // mode 1: BREADY already high before BVALID rises (zero-wait acceptance)
    task automatic b_recv_early;
        output [1:0] resp;
        begin
            bready <= 1'b1;
            @(posedge aclk);
            while (!bvalid) @(posedge aclk);
            resp = bresp;
            bready <= 1'b0;
        end
    endtask

    // mode 2: BREADY toggles randomly every cycle until a handshake occurs
    task automatic b_recv_rand;
        output [1:0] resp;
        reg done;
        begin
            done = 1'b0;
            bready <= ($random(seed) & 1);
            while (!done) begin
                @(posedge aclk);
                if (bvalid && bready) begin
                    done = 1'b1;
                    resp = bresp;
                end
                if (done) bready <= 1'b0;
                else      bready <= ($random(seed) & 1);
            end
        end
    endtask

    task automatic b_recv_mode;
        input  integer mode;
        input  integer dly;
        output [1:0]   resp;
        begin
            case (mode)
                1:       b_recv_early(resp);
                2:       b_recv_rand(resp);
                default: b_recv(dly, resp);
            endcase
        end
    endtask

    // R channel receivers (same three styles) -------------------------------
    task automatic r_recv;
        input  integer          dly;
        output [DATA_WIDTH-1:0] data;
        output [1:0]            resp;
        begin
            rready <= 1'b0;
            @(posedge aclk);
            while (!rvalid) @(posedge aclk);
            repeat (dly) @(posedge aclk);
            rready <= 1'b1;
            @(posedge aclk);
            data = rdata;
            resp = rresp;
            rready <= 1'b0;
        end
    endtask

    task automatic r_recv_early;
        output [DATA_WIDTH-1:0] data;
        output [1:0]            resp;
        begin
            rready <= 1'b1;
            @(posedge aclk);
            while (!rvalid) @(posedge aclk);
            data = rdata;
            resp = rresp;
            rready <= 1'b0;
        end
    endtask

    task automatic r_recv_rand;
        output [DATA_WIDTH-1:0] data;
        output [1:0]            resp;
        reg done;
        begin
            done = 1'b0;
            rready <= ($random(seed) & 1);
            while (!done) begin
                @(posedge aclk);
                if (rvalid && rready) begin
                    done = 1'b1;
                    data = rdata;
                    resp = rresp;
                end
                if (done) rready <= 1'b0;
                else      rready <= ($random(seed) & 1);
            end
        end
    endtask

    task automatic r_recv_mode;
        input  integer          mode;
        input  integer          dly;
        output [DATA_WIDTH-1:0] data;
        output [1:0]            resp;
        begin
            case (mode)
                1:       r_recv_early(data, resp);
                2:       r_recv_rand(data, resp);
                default: r_recv(dly, data, resp);
            endcase
        end
    endtask

    //--------------------------------------------------------------------------
    // Transaction-level checkers (drive + check response + update model)
    //--------------------------------------------------------------------------
    integer wen_cnt, ren_cnt;                     // shim strobes seen by monitor

    task automatic write_chk;
        input [ADDR_WIDTH-1:0] a;
        input [DATA_WIDTH-1:0] d;
        input [STRB_W-1:0]     s;
        input integer          awd;               // AW delay (cycles)
        input integer          wd;                // W  delay (cycles)
        input integer          mode;              // B receiver style
        input integer          bd;                // BREADY delay (mode 0)
        reg [1:0] r;
        integer   wc0;
        begin
            wc0 = wen_cnt;
            fork
                aw_send(a, awd);
                w_send(d, s, wd);
            join
            b_recv_mode(mode, bd, r);
            if (exp_ok(a)) begin
                check(r === OKAY, "write to valid addr: BRESP != OKAY");
                check(wen_cnt === wc0 + 1, "write to valid addr: wen must pulse exactly once");
                model_write(a, d, s);
            end else begin
                check(r === SLVERR, "write to invalid addr: BRESP != SLVERR");
                check(wen_cnt === wc0, "write to invalid addr: wen must NOT pulse");
            end
        end
    endtask

    task automatic read_chk;
        input [ADDR_WIDTH-1:0] a;
        input integer          ard;
        input integer          mode;
        input integer          rd;
        reg [DATA_WIDTH-1:0] d;
        reg [1:0]            r;
        integer              rc0;
        begin
            rc0 = ren_cnt;
            ar_send(a, ard);
            r_recv_mode(mode, rd, d, r);
            if (exp_ok(a)) begin
                check(r === OKAY, "read of valid addr: RRESP != OKAY");
                check_eq(d, model_read(a), "read of valid addr: RDATA mismatch");
                check(ren_cnt === rc0 + 1, "read of valid addr: ren must pulse exactly once");
            end else begin
                check(r === SLVERR, "read of invalid addr: RRESP != SLVERR");
                check_eq(d, 0, "read of invalid addr: RDATA must be 0, not garbage");
                check(ren_cnt === rc0, "read of invalid addr: ren must NOT pulse");
            end
        end
    endtask

    task automatic read_all_regs;
        integer k;
        begin
            for (k = 0; k < NUM_REGS; k = k + 1)
                read_chk(reg_addr(k), 0, 0, 0);
        end
    endtask

    //--------------------------------------------------------------------------
    // Protocol monitor + coverage  (always on, independent of the tests)
    //--------------------------------------------------------------------------
    wire awhs = awvalid && awready;
    wire whs  = wvalid  && wready;
    wire bhs  = bvalid  && bready;
    wire arhs = arvalid && arready;
    wire rhs  = rvalid  && rready;

    integer aw_cnt, w_cnt, b_cnt, ar_cnt, r_cnt;
    integer idle_cnt;
    reg                  p_rstn, p_bvalid, p_bready, p_rvalid, p_rready;
    reg                  p_awhs, p_whs, p_arhs;
    reg [1:0]            p_bresp, p_rresp;
    reg [DATA_WIDTH-1:0] p_rdata;

    // coverage bins
    integer cov_aw_first, cov_w_first, cov_simul;
    integer cov_bstall, cov_rstall, cov_slverr_w, cov_slverr_r;
    integer cov_partial_strb, cov_zero_strb, cov_raw, cov_arb;
    integer cov_b2b_aw, cov_b2b_w, cov_b2b_ar;

    always @(posedge aclk) begin
        if (!aresetn) begin
            aw_cnt <= 0; w_cnt <= 0; b_cnt <= 0; ar_cnt <= 0; r_cnt <= 0;
        end else begin
            // ---- stability: once VALID is up it must stay up, payload frozen
            if (p_rstn) begin
                if (p_bvalid && !p_bready) begin
                    check(bvalid === 1'b1,   "B: BVALID dropped before BREADY");
                    check(bresp  === p_bresp, "B: BRESP changed while stalled");
                end
                if (p_rvalid && !p_rready) begin
                    check(rvalid === 1'b1,   "R: RVALID dropped before RREADY");
                    check(rresp  === p_rresp, "R: RRESP changed while stalled");
                    check(rdata  === p_rdata, "R: RDATA changed while stalled");
                end
            end
            // ---- no X on control / on payload when valid
            check((^{awready, wready, arready, bvalid, rvalid}) !== 1'bx,
                  "X/Z on a control output");
            if (bvalid) check((bresp === OKAY) || (bresp === SLVERR), "B: illegal BRESP code");
            if (rvalid) check((rresp === OKAY) || (rresp === SLVERR), "R: illegal RRESP code");
            if (rvalid) check((^rdata) !== 1'bx, "R: X on RDATA while RVALID");
            // ---- a response may only exist after its request(s) were accepted
            if (bvalid) check((aw_cnt > b_cnt) && (w_cnt > b_cnt),
                              "B: BVALID without both AW and W accepted");
            if (rvalid) check(ar_cnt > r_cnt, "R: RVALID without AR accepted");
            // ---- shim-side sanity
            check(!(shim_wen && shim_ren), "shim: wen and ren in the same cycle");
            if (shim_wen) check(exp_ok(shim_addr), "shim: wen to out-of-range address");
            if (shim_ren) check(exp_ok(shim_addr), "shim: ren to out-of-range address");

            // ---- handshake bookkeeping
            if (awhs) aw_cnt <= aw_cnt + 1;
            if (whs)  w_cnt  <= w_cnt  + 1;
            if (bhs)  b_cnt  <= b_cnt  + 1;
            if (arhs) ar_cnt <= ar_cnt + 1;
            if (rhs)  r_cnt  <= r_cnt  + 1;

            // ---- coverage
            if (awhs && whs)                           cov_simul    <= cov_simul + 1;
            else if (whs && !awhs && (aw_cnt > w_cnt)) cov_aw_first <= cov_aw_first + 1;
            else if (awhs && !whs && (w_cnt > aw_cnt)) cov_w_first  <= cov_w_first + 1;
            if (bvalid && !bready)                     cov_bstall   <= cov_bstall + 1;
            if (rvalid && !rready)                     cov_rstall   <= cov_rstall + 1;
            if (bhs && bresp === SLVERR)               cov_slverr_w <= cov_slverr_w + 1;
            if (rhs && rresp === SLVERR)               cov_slverr_r <= cov_slverr_r + 1;
            if (whs && (|wstrb) && !(&wstrb))          cov_partial_strb <= cov_partial_strb + 1;
            if (whs && (wstrb === {STRB_W{1'b0}}))     cov_zero_strb    <= cov_zero_strb + 1;
            if (p_awhs && awvalid)                     cov_b2b_aw   <= cov_b2b_aw + 1;
            if (p_whs  && wvalid)                      cov_b2b_w    <= cov_b2b_w + 1;
            if (p_arhs && arvalid)                     cov_b2b_ar   <= cov_b2b_ar + 1;
            if (dut.u_slave.ar_got && dut.u_slave.do_write) cov_arb <= cov_arb + 1;
        end
        // ---- hang detector: no handshake on ANY channel for 300 cycles = dead
        if (!aresetn || awhs || whs || bhs || arhs || rhs) idle_cnt <= 0;
        else begin
            idle_cnt <= idle_cnt + 1;
            if (idle_cnt == 300) begin
                $display("[%0t] FAIL: HANG - no AXI handshake for 300 cycles", $time);
                $display("RESULT: FAILED (hang)");
                $finish;
            end
        end
        // shim strobe counters never reset (tests only use deltas)
        if (shim_wen) wen_cnt <= wen_cnt + 1;
        if (shim_ren) ren_cnt <= ren_cnt + 1;

        p_rstn   <= aresetn;
        p_bvalid <= bvalid;  p_bready <= bready;  p_bresp <= bresp;
        p_rvalid <= rvalid;  p_rready <= rready;  p_rresp <= rresp;  p_rdata <= rdata;
        p_awhs   <= awhs;    p_whs    <= whs;     p_arhs  <= arhs;
    end

    //--------------------------------------------------------------------------
    // Test bookkeeping helpers
    //--------------------------------------------------------------------------
    task begin_test;
        input [8*80-1:0] name;
        begin
            test_err0 = errors;
            $display("---- %0s", name);
        end
    endtask

    task end_test;
        begin
            if (errors == test_err0) $display("     PASS");
            else                     $display("     FAIL (%0d new errors)", errors - test_err0);
        end
    endtask

    task do_reset;
        input integer cycles;
        begin
            aresetn <= 1'b0;
            repeat (cycles) @(posedge aclk);
            aresetn <= 1'b1;
            @(posedge aclk);
        end
    endtask

    integer ii;
    task zero_model;
        begin
            for (ii = 0; ii < NUM_REGS; ii = ii + 1) model[ii] = {DATA_WIDTH{1'b0}};
        end
    endtask

    //==========================================================================
    // TEST 1 : reset state
    //==========================================================================
    task test_reset_state;
        begin
            begin_test("T1  reset state");
            check(awready === 1'b1 && wready === 1'b1 && arready === 1'b1,
                  "after reset: all *READY must be high");
            check(bvalid === 1'b0 && rvalid === 1'b0, "after reset: BVALID/RVALID must be low");
            read_all_regs;                        // every register resets to 0
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 2 : all three write-arrival orderings (spec edge case #1)
    //==========================================================================
    task test_write_orderings;
        reg [ADDR_WIDTH-1:0] a;
        reg [DATA_WIDTH-1:0] d;
        reg [1:0] r;
        integer wc0, gap;
        begin
            begin_test("T2  write ordering: AW-first, W-first, simultaneous");

            // --- AW first, W withheld for 6 cycles: slave must latch AW and WAIT
            a = ra(1); d = rnd_data(0); wc0 = wen_cnt;
            aw_send(a, 0);
            repeat (6) @(posedge aclk);
            check(bvalid === 1'b0, "AW-first: BVALID must not rise before W arrives");
            check(wen_cnt === wc0, "AW-first: internal write must wait for W");
            w_send(d, ALL_ONES, 0);
            b_recv(0, r);
            check(r === OKAY, "AW-first: BRESP");
            check(wen_cnt === wc0 + 1, "AW-first: exactly one internal write");
            model_write(a, d, ALL_ONES);
            read_chk(a, 0, 0, 0);

            // --- W first, AW withheld for 6 cycles
            a = ra(2); d = rnd_data(0); wc0 = wen_cnt;
            w_send(d, ALL_ONES, 0);
            repeat (6) @(posedge aclk);
            check(bvalid === 1'b0, "W-first: BVALID must not rise before AW arrives");
            check(wen_cnt === wc0, "W-first: internal write must wait for AW");
            aw_send(a, 0);
            b_recv(0, r);
            check(r === OKAY, "W-first: BRESP");
            check(wen_cnt === wc0 + 1, "W-first: exactly one internal write");
            model_write(a, d, ALL_ONES);
            read_chk(a, 0, 0, 0);

            // --- simultaneous
            write_chk(ra(3), rnd_data(0), ALL_ONES, 0, 0, 0, 0);
            read_chk(ra(3), 0, 0, 0);

            // --- sweep of relative skews 1..5 cycles in both directions
            for (gap = 1; gap <= 5; gap = gap + 1) begin
                write_chk(ra(4), rnd_data(0), ALL_ONES, 0,   gap, 0, 0);  // AW earlier
                read_chk (ra(4), 0, 0, 0);
                write_chk(ra(5), rnd_data(0), ALL_ONES, gap, 0,   0, 0);  // W earlier
                read_chk (ra(5), 0, 0, 0);
            end
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 3 : byte-lane strobes
    //==========================================================================
    task test_wstrb;
        integer lane, k;
        reg [ADDR_WIDTH-1:0] a;
        reg [STRB_W-1:0] alt;
        begin
            begin_test("T3  wstrb byte-lane writes");
            a = ra(6);

            // single lane at a time over a known background
            for (lane = 0; lane < STRB_W; lane = lane + 1) begin
                write_chk(a, rnd_data(0), ALL_ONES, 0, 0, 0, 0);          // background
                write_chk(a, rnd_data(0), (1 << lane), 0, 0, 0, 0);       // one lane
                read_chk(a, 0, 0, 0);
            end
            // all lanes except one
            for (lane = 0; lane < STRB_W; lane = lane + 1) begin
                write_chk(a, rnd_data(0), ALL_ONES, 0, 0, 0, 0);
                write_chk(a, rnd_data(0), (ALL_ONES & ~(1 << lane)), 0, 0, 0, 0);
                read_chk(a, 0, 0, 0);
            end
            // WSTRB = 0: legal, OKAY, and must change nothing
            write_chk(a, rnd_data(0), ALL_ONES, 0, 0, 0, 0);
            write_chk(a, rnd_data(0), {STRB_W{1'b0}}, 0, 0, 0, 0);
            read_chk(a, 0, 0, 0);
            // alternating lanes, both polarities
            for (k = 0; k < STRB_W; k = k + 1) alt[k] = k[0];
            write_chk(a, rnd_data(0), alt,  0, 0, 0, 0);  read_chk(a, 0, 0, 0);
            write_chk(a, rnd_data(0), ~alt, 0, 0, 0, 0);  read_chk(a, 0, 0, 0);

            // hand-computed directed example (32-bit configuration only)
            if (DATA_WIDTH == 32) begin
                write_chk(a, 32'hAABBCCDD, ALL_ONES, 0, 0, 0, 0);
                write_chk(a, 32'h11223344, 4'b0101,  0, 0, 0, 0);
                check_eq(model_read(a), 32'hAA22CC44, "model self-check of hand-computed merge");
                read_chk(a, 0, 0, 0);          // DUT must return 32'hAA22CC44
            end
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 4 : read-after-write to the same address (spec edge case #2)
    //==========================================================================
    task test_raw;
        integer n, m;
        reg [ADDR_WIDTH-1:0] a;
        begin
            begin_test("T4  read immediately after write, same address");
            for (n = 0; n < 24; n = n + 1) begin
                a = reg_addr(rnd_n(NUM_REGS));
                m = n % 3;                                   // vary B-receiver style
                write_chk(a, rnd_data(0), ALL_ONES, rnd_n(2), rnd_n(2), m, 0);
                cov_raw = cov_raw + 1;
                read_chk(a, 0, 0, 0);                        // AR in the very next cycle
            end
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 5 : out-of-range -> SLVERR (spec edge case #3)
    //==========================================================================
    task test_slverr;
        integer k;
        reg [ADDR_WIDTH-1:0] inv [0:6];
        begin
            begin_test("T5  out-of-range access returns SLVERR, never OKAY+garbage");
            // known non-zero contents so "unchanged" is meaningful
            for (k = 0; k < NUM_REGS; k = k + 1)
                write_chk(reg_addr(k), rnd_data(0) | 1, ALL_ONES, 0, 0, 0, 0);

            // boundary: last valid byte is OKAY, first invalid byte is SLVERR
            write_chk(reg_addr(NUM_REGS) - 1, rnd_data(0), ALL_ONES, 0, 0, 0, 0);
            read_chk (reg_addr(NUM_REGS) - 1, 0, 0, 0);
            read_chk (reg_addr(NUM_REGS - 1), 0, 0, 0);

            inv[0] = reg_addr(NUM_REGS);                       // first invalid word
            inv[1] = reg_addr(NUM_REGS + 1);
            inv[2] = reg_addr(NUM_REGS) + 1;                   // unaligned, invalid
            inv[3] = reg_addr(NUM_REGS + 7) + STRB_W - 1;
            inv[4] = {1'b1, {(ADDR_WIDTH-1){1'b0}}};           // MSB only
            inv[5] = {ADDR_WIDTH{1'b1}};                       // all ones
            inv[6] = {ADDR_WIDTH{1'b1}} & ~(STRB_W - 1);       // top aligned word
            for (k = 0; k < 7; k = k + 1) begin
                write_chk(inv[k], rnd_data(0), ALL_ONES, k % 3, (k + 1) % 3, 0, 0);
                read_chk (inv[k], k % 2, 0, 0);
            end
            // out-of-range write with different arrival orders and B back-pressure
            write_chk(inv[0], rnd_data(0), ALL_ONES, 0, 4, 0, 3);
            write_chk(inv[1], rnd_data(0), ALL_ONES, 4, 0, 0, 3);
            read_chk (inv[2], 0, 0, 5);

            // none of that may have disturbed any real register
            read_all_regs;
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 6 : sub-word (unaligned) byte offsets alias to their word
    //==========================================================================
    task test_unaligned;
        integer off;
        begin
            begin_test("T6  byte offsets inside a word alias to that word");
            for (off = 0; off < STRB_W; off = off + 1) begin
                write_chk(ra(7) + off, rnd_data(0), ALL_ONES, 0, 0, 0, 0);
                read_chk (ra(7) + ((off + 1) % STRB_W), 0, 0, 0);
            end
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 7 : master back-pressure - BREADY / RREADY held low
    //==========================================================================
    task test_backpressure;
        reg [ADDR_WIDTH-1:0] a1;
        reg [DATA_WIDTH-1:0] d1, d2, rd1, rd2;
        reg [1:0] r1, r2, rr1, rr2;
        integer wc0;
        begin
            begin_test("T7  BREADY/RREADY de-asserted mid-transaction");

            // (a) single write, BREADY held low 9 cycles after BVALID
            write_chk(ra(3), rnd_data(0), ALL_ONES, 0, 0, 0, 9);
            // (b) single read, RREADY held low 9 cycles after RVALID
            read_chk(ra(3), 0, 0, 9);

            // (c) second write offered while the first B is still stalled;
            //     same address, so final value proves ordering and no data loss
            a1 = ra(5); d1 = rnd_data(0); d2 = rnd_data(0); wc0 = wen_cnt;
            fork
                begin : thrA
                    fork
                        aw_send(a1, 0);
                        w_send(d1, ALL_ONES, 0);
                    join
                    b_recv(10, r1);          // B#1 stalled for 10 cycles
                    b_recv(0,  r2);          // then B#2
                end
                begin : thrB
                    repeat (3) @(posedge aclk);
                    aw_send(a1, 0);          // AW#2 pushed while B#1 pending
                end
                begin : thrC
                    repeat (3) @(posedge aclk);
                    w_send(d2, ALL_ONES, 0); // W#2 pushed while B#1 pending
                end
            join
            check(r1 === OKAY && r2 === OKAY, "stalled B: both BRESP must be OKAY");
            check(wen_cnt === wc0 + 2, "stalled B: exactly two internal writes");
            model_write(a1, d1, ALL_ONES);
            model_write(a1, d2, ALL_ONES);
            read_chk(a1, 0, 0, 0);           // must be d2

            // (d) second AR offered while the first R is stalled
            write_chk(ra(6), rnd_data(0), ALL_ONES, 0, 0, 0, 0);
            write_chk(ra(7), rnd_data(0), ALL_ONES, 0, 0, 0, 0);
            fork
                begin : thrD
                    ar_send(ra(6), 0);
                    r_recv(10, rd1, rr1);    // R#1 stalled for 10 cycles
                    r_recv(0,  rd2, rr2);
                end
                begin : thrE
                    repeat (3) @(posedge aclk);
                    ar_send(ra(7), 0);
                end
            join
            check(rr1 === OKAY && rr2 === OKAY, "stalled R: both RRESP must be OKAY");
            check_eq(rd1, model_read(ra(6)), "stalled R: first RDATA");
            check_eq(rd2, model_read(ra(7)), "stalled R: second RDATA");
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 8 : back-to-back streams, VALID kept high with no idle cycle
    //==========================================================================
    localparam N_STREAM = 16;
    reg [ADDR_WIDTH-1:0] s_addr [0:N_STREAM-1];
    reg [DATA_WIDTH-1:0] s_data [0:N_STREAM-1];
    reg [STRB_W-1:0]     s_strb [0:N_STREAM-1];

    task fill_stream;
        integer x;
        begin
            for (x = 0; x < N_STREAM; x = x + 1) begin
                s_addr[x] = pick_addr(0);
                s_data[x] = rnd_data(0);
                s_strb[x] = (rnd_n(3) == 0) ? ALL_ONES : rnd_data(0);
            end
        end
    endtask

    // mode: 0 = BREADY delayed by bdly, 1 = BREADY always high
    task run_write_stream;
        input integer mode;
        input integer bdly;
        integer wc0, nvalid, x;
        begin
            fill_stream;
            nvalid = 0;
            for (x = 0; x < N_STREAM; x = x + 1) if (exp_ok(s_addr[x])) nvalid = nvalid + 1;
            wc0 = wen_cnt;
            fork
                begin : awt
                    integer p;
                    for (p = 0; p < N_STREAM; p = p + 1) aw_send(s_addr[p], 0);
                end
                begin : wt
                    integer q;
                    for (q = 0; q < N_STREAM; q = q + 1) w_send(s_data[q], s_strb[q], 0);
                end
                begin : bt
                    integer z;
                    reg [1:0] rr;
                    for (z = 0; z < N_STREAM; z = z + 1) begin
                        b_recv_mode(mode, bdly, rr);
                        check(rr === (exp_ok(s_addr[z]) ? OKAY : SLVERR),
                              "write stream: BRESP of transaction z");
                    end
                end
            join
            check(wen_cnt === wc0 + nvalid, "write stream: wen count != number of valid writes");
            for (x = 0; x < N_STREAM; x = x + 1) model_write(s_addr[x], s_data[x], s_strb[x]);
        end
    endtask

    task run_read_stream;
        input integer mode;
        input integer rdly;
        integer rc0, nvalid, x;
        begin
            fill_stream;
            nvalid = 0;
            for (x = 0; x < N_STREAM; x = x + 1) if (exp_ok(s_addr[x])) nvalid = nvalid + 1;
            rc0 = ren_cnt;
            fork
                begin : art
                    integer p;
                    for (p = 0; p < N_STREAM; p = p + 1) ar_send(s_addr[p], 0);
                end
                begin : rt
                    integer z;
                    reg [DATA_WIDTH-1:0] dd;
                    reg [1:0] rr;
                    for (z = 0; z < N_STREAM; z = z + 1) begin
                        r_recv_mode(mode, rdly, dd, rr);
                        if (exp_ok(s_addr[z])) begin
                            check(rr === OKAY, "read stream: RRESP of valid read");
                            check_eq(dd, model_read(s_addr[z]), "read stream: RDATA mismatch");
                        end else begin
                            check(rr === SLVERR, "read stream: RRESP of invalid read");
                            check_eq(dd, 0, "read stream: RDATA of invalid read must be 0");
                        end
                    end
                end
            join
            check(ren_cnt === rc0 + nvalid, "read stream: ren count != number of valid reads");
        end
    endtask

    task test_back_to_back;
        begin
            begin_test("T8  back-to-back transactions, no idle cycle on a channel");
            run_write_stream(0, 0);          // BREADY accepted ASAP
            run_write_stream(1, 0);          // BREADY permanently high
            run_write_stream(0, 5);          // BREADY slow -> next AW/W must wait
            read_all_regs;                   // everything the streams wrote
            run_read_stream(0, 0);
            run_read_stream(1, 0);
            run_read_stream(0, 5);
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 9 : simultaneous read and write (shared shim address bus)
    //==========================================================================
    task test_concurrent_rw;
        integer it;
        reg [ADDR_WIDTH-1:0] wa, rda;
        reg [DATA_WIDTH-1:0] d, old, rd;
        reg [1:0] wr, rr;
        begin
            begin_test("T9  concurrent read + write (arbitration, same/different addr)");
            for (it = 0; it < 40; it = it + 1) begin
                wa = reg_addr(rnd_n(NUM_REGS));
                rda = (rnd_n(3) == 0) ? wa : reg_addr(rnd_n(NUM_REGS));
                d  = rnd_data(0);
                old = model_read(rda);
                fork
                    begin
                        fork
                            aw_send(wa, rnd_n(4));
                            w_send(d, ALL_ONES, rnd_n(4));
                        join
                        b_recv(rnd_n(3), wr);
                    end
                    begin
                        ar_send(rda, rnd_n(5));
                        r_recv(rnd_n(3), rd, rr);
                    end
                join
                model_write(wa, d, ALL_ONES);
                check(wr === OKAY && rr === OKAY, "concurrent: responses must be OKAY");
                if ((rda >> ADDR_LSB) == (wa >> ADDR_LSB))
                    check(rd === old || rd === d, "concurrent same addr: read must be old or new value");
                else
                    check_eq(rd, old, "concurrent different addr: read corrupted by write");
                read_chk(wa, 0, 0, 0);       // final value must be the written one
            end
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 10 : constrained-random regression
    //==========================================================================
    task test_random;
        integer it, kind;
        reg [STRB_W-1:0] s;
        begin
            begin_test("T10 constrained-random mixed traffic");
            for (it = 0; it < NUM_RANDOM; it = it + 1) begin
                kind = rnd_n(100);
                if (kind < 50) begin
                    s = (rnd_n(3) == 0) ? ALL_ONES : rnd_data(0);
                    write_chk(pick_addr(0), rnd_data(0), s,
                              rnd_n(5), rnd_n(5), rnd_n(3), rnd_n(7));
                end else if (kind < 90) begin
                    read_chk(pick_addr(0), rnd_n(4), rnd_n(3), rnd_n(7));
                end else begin
                    run_write_stream(rnd_n(2), rnd_n(4));
                    run_read_stream (rnd_n(2), rnd_n(4));
                end
            end
            read_all_regs;
            end_test;
        end
    endtask

    //==========================================================================
    // TEST 11 : reset in the middle of pending responses
    //==========================================================================
    task test_reset_mid;
        begin
            begin_test("T11 reset while B and R responses are pending");
            fork
                aw_send(ra(2), 0);
                w_send(rnd_data(0), ALL_ONES, 0);
            join
            ar_send(ra(2), 0);
            repeat (6) @(posedge aclk);
            check(bvalid === 1'b1 && rvalid === 1'b1, "pre-reset: B and R must be pending");
            aresetn <= 1'b0;
            repeat (3) @(posedge aclk);
            aresetn <= 1'b1;
            @(posedge aclk);
            check(bvalid === 1'b0 && rvalid === 1'b0, "post-reset: BVALID/RVALID must clear");
            check(awready === 1'b1 && wready === 1'b1 && arready === 1'b1,
                  "post-reset: all *READY must be high");
            zero_model;                      // demo register file clears on reset too
            read_all_regs;
            // and the slave still works afterwards
            write_chk(ra(9), rnd_data(0), ALL_ONES, 0, 0, 0, 0);
            read_chk (ra(9), 0, 0, 0);
            end_test;
        end
    endtask

    //==========================================================================
    // Main sequence
    //==========================================================================
    initial begin
        seed = 32'h1BADCAFE;
        if ($value$plusargs("seed=%d", seed)) $display("seed = %0d (from +seed)", seed);
        errors = 0; checks = 0; test_err0 = 0;
        wen_cnt = 0; ren_cnt = 0; idle_cnt = 0;
        aw_cnt = 0; w_cnt = 0; b_cnt = 0; ar_cnt = 0; r_cnt = 0;
        cov_aw_first = 0; cov_w_first = 0; cov_simul = 0;
        cov_bstall = 0; cov_rstall = 0; cov_slverr_w = 0; cov_slverr_r = 0;
        cov_partial_strb = 0; cov_zero_strb = 0; cov_raw = 0; cov_arb = 0;
        cov_b2b_aw = 0; cov_b2b_w = 0; cov_b2b_ar = 0;
        p_rstn = 1'b0; p_bvalid = 1'b0; p_bready = 1'b0; p_rvalid = 1'b0; p_rready = 1'b0;
        p_awhs = 1'b0; p_whs = 1'b0; p_arhs = 1'b0;
        p_bresp = 2'b00; p_rresp = 2'b00; p_rdata = {DATA_WIDTH{1'b0}};

        awvalid = 1'b0; wvalid = 1'b0; arvalid = 1'b0; bready = 1'b0; rready = 1'b0;
        awaddr = {ADDR_WIDTH{1'b0}}; araddr = {ADDR_WIDTH{1'b0}};
        wdata  = {DATA_WIDTH{1'b0}}; wstrb  = {STRB_W{1'b0}};
        aresetn = 1'b0;
        zero_model;

        $display("==== tb_axi4_lite_slave : ADDR_WIDTH=%0d DATA_WIDTH=%0d NUM_REGS=%0d ====",
                 ADDR_WIDTH, DATA_WIDTH, NUM_REGS);

        repeat (5) @(posedge aclk);
        aresetn <= 1'b1;
        repeat (2) @(posedge aclk);

        test_reset_state;
        test_write_orderings;
        test_wstrb;
        test_raw;
        test_slverr;
        test_unaligned;
        test_backpressure;
        test_back_to_back;
        test_concurrent_rw;
        test_random;
        test_reset_mid;

        repeat (5) @(posedge aclk);

        // ---- functional coverage: every bin must have been hit ----------
        $display("---- functional coverage (hits)");
        $display("     write AW-first            : %0d", cov_aw_first);
        $display("     write W-first             : %0d", cov_w_first);
        $display("     write simultaneous        : %0d", cov_simul);
        $display("     BVALID stalled by BREADY  : %0d cycles", cov_bstall);
        $display("     RVALID stalled by RREADY  : %0d cycles", cov_rstall);
        $display("     SLVERR on write / read    : %0d / %0d", cov_slverr_w, cov_slverr_r);
        $display("     partial WSTRB / zero WSTRB: %0d / %0d", cov_partial_strb, cov_zero_strb);
        $display("     read-after-write          : %0d", cov_raw);
        $display("     back-to-back AW / W / AR  : %0d / %0d / %0d", cov_b2b_aw, cov_b2b_w, cov_b2b_ar);
        $display("     write beat read (arbitr.) : %0d", cov_arb);
        check(cov_aw_first > 0,     "coverage: AW-first never exercised");
        check(cov_w_first  > 0,     "coverage: W-first never exercised");
        check(cov_simul    > 0,     "coverage: simultaneous AW/W never exercised");
        check(cov_bstall   > 0,     "coverage: BREADY back-pressure never exercised");
        check(cov_rstall   > 0,     "coverage: RREADY back-pressure never exercised");
        check(cov_slverr_w > 0,     "coverage: SLVERR write never exercised");
        check(cov_slverr_r > 0,     "coverage: SLVERR read never exercised");
        if (STRB_W > 1) check(cov_partial_strb > 0, "coverage: partial WSTRB never exercised");
        check(cov_zero_strb > 0,    "coverage: zero WSTRB never exercised");
        check(cov_raw      > 0,     "coverage: read-after-write never exercised");
        check(cov_b2b_aw > 0 && cov_b2b_w > 0 && cov_b2b_ar > 0,
              "coverage: back-to-back never exercised");
        check(cov_arb      > 0,     "coverage: read/write arbitration never exercised");

        $display("====================================================================");
        $display(" checks executed : %0d", checks);
        $display(" errors          : %0d", errors);
        if (errors == 0) $display(" RESULT: ALL TESTS PASSED");
        else             $display(" RESULT: FAILED");
        $display("====================================================================");
        $finish;
    end

    //--------------------------------------------------------------------------
    // Watchdog and waveform dump
    //--------------------------------------------------------------------------
    initial begin
        #(5_000_000 + NUM_RANDOM * 50_000);       // ~25 ms for 400 random ops (run needs ~0.1 ms)
        $display("RESULT: FAILED (global simulation timeout)");
        $finish;
    end

    initial begin
        $dumpfile("sim/axi4_lite_slave.vcd");
        $dumpvars(0, tb_axi4_lite_slave);
    end

endmodule
