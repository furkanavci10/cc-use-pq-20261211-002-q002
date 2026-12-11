`timescale 1ns/1ps
`include "ledger_codes.vh"
// Acceptance coverage for the approved in-session tariff transition.
// Two sessions with identical total usage are exercised:
//   - a boundary reading that locates the effective point (exact split), and
//   - only two endpoint readings bracketing the point (evidenced range).
// It also checks counter wrap, out-of-order supplementary evidence, invoice
// immutability, and independent operation while another berth's export pauses.
module switch_tb;
    `include "harness.svh"

    function [63:0] switch_payload;
        input [15:0] meter;
        input [7:0] seq;
        input [23:0] value;
        input [1:0] slot;
        input [7:0] revision;
        begin
            // value [23:0], sequence [31:24], meter [47:32], slot [49:48],
            // revision [57:50]; all other bits zero.
            switch_payload = {6'b0, revision[7:0], slot[1:0], meter[15:0],
                              seq[7:0], value[23:0]};
        end
    endfunction

    task switch_cmd;
        input [1:0] bay;
        input [15:0] session;
        input [63:0] payload;
        input [4:0] status;
        begin
            transact(`OP_SWITCH, bay, session, payload, status);
        end
    endtask

    // Read-only probe: bit 63 marks a state query that never changes the
    // registered transition, so it can be repeated without side effects.
    task query_switch;
        input [1:0] qbay;
        input [15:0] qsession;
        input [15:0] qmeter;
        input [7:0] qseq;
        input [23:0] qvalue;
        begin
            transact(`OP_SWITCH, qbay, qsession,
                     switch_payload(qmeter, qseq, qvalue, 1, 1) | 64'h8000000000000000,
                     `ST_OK);
        end
    endtask

    reg [159:0] saved_invoice;
    reg [23:0] bcount;
    integer j;

    task ship_invoice;
        input [159:0] expected;
        begin
            @(negedge clk);
            expect_eq(invoice_valid, 1, "dispatcher has an invoice");
            expect_eq(invoice_data, expected, "pre-edge record stable");
            invoice_ready = 1;
            @(posedge clk);
            #1;
            expect_eq(last_invoice, expected, "receiver accepted exact invoice");
            @(negedge clk);
            invoice_ready = 0;
        end
    endtask

    initial begin
        reset_bus();

        // Two tariffs: slot 0 price 10 opens the contract, slot 1 price 20 is
        // the approved transition target (each installed at revision 1).
        add_rate(0, 0, 10);
        add_rate(1, 0, 20);

        // ---------------------------------------------------------------
        // Scenario A: located boundary -> exact two-tariff settlement.
        // Anchor 100, readings 140 (below) then 180 (boundary) then 220.
        // Total usage 120: old leg 80 at 10, new leg 40 at 20.
        // ---------------------------------------------------------------
        open_bay(0, 1, 0, 77, 24'hffffff);
        sample(0, 1, 77, 0, 100, `ST_OK);
        sample(0, 1, 77, 1, 140, `ST_OK);
        // Register the transition effective at meter value 180, sequence 2.
        switch_cmd(0, 1, switch_payload(77, 2, 180, 1, 1), `ST_OK);
        expect_eq(result[23:0], 180, "boundary value retained");
        expect_eq(result[31:24], 2, "boundary sequence retained");
        expect_eq(result[55:32], 0, "xcross units");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 0, "proven flag");
        // A duplicate identical registration is an idempotent retry.
        switch_cmd(0, 1, switch_payload(77, 2, 180, 1, 1), `ST_RETRY);
        // A reading landing exactly on the boundary proves the point.
        sample(0, 1, 77, 2, 180, `ST_OK);
        query_switch(0, 1, 77, 2, 180);
        expect_eq(result[55:32], 0, "xcross units");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 1, "proven flag");
        // New-side readings after the proven point.
        sample(0, 1, 77, 3, 220, `ST_OK);
        query_switch(0, 1, 77, 2, 180);
        expect_eq(result[55:32], 0, "xcross units");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 1, "proven flag");
        // Charge book still reports total units at the opening tariff; the
        // invoice recombines the two legs.
        transact(`OP_CHARGE, 0, 0, 0, `ST_OK);
        expect_eq(result[31:0], 120, "total metered units unchanged by tariff");
        transact(`OP_FINISH, 0, 1, 0, `ST_OK);
        // 80*10 + 40*20 = 800 + 800 = 1600, fully determined, not partial.
        check_invoice(result, 0, 1, 1, 10, 120, 1600, 3'b000);
        expect_eq(result[149], 0, "located boundary is not an incomplete bill");

        // ---------------------------------------------------------------
        // Scenario B: only bracketing endpoints -> evidenced range.
        // Anchor 100, endpoints 140 and 220, boundary 200 is interior and
        // never sampled. Total usage again 120.
        // ---------------------------------------------------------------
        open_bay(1, 2, 0, 88, 24'hffffff);
        sample(1, 2, 88, 0, 100, `ST_OK);
        sample(1, 2, 88, 1, 140, `ST_OK);
        // Register the transition at the future meter point 200.
        switch_cmd(1, 2, switch_payload(88, 5, 200, 1, 1), `ST_OK);
        // Boundary 200 is a future point beyond the newest reading (140), so no
        // cross segment exists yet; the bracket starts at the last reading.
        query_switch(1, 2, 88, 5, 200);
        expect_eq(result[55:32], 0, "xcross units before any crossing");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 0, "proven flag");
        // The next reading strides from 140 to 220 over boundary 200 without
        // landing on it: the whole 80-unit delta becomes the cross segment.
        sample(1, 2, 88, 2, 220, `ST_OK);
        query_switch(1, 2, 88, 5, 200);
        expect_eq(result[55:32], 80, "xcross units after straddle");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 0, "proven flag");
        transact(`OP_FINISH, 1, 2, 0, `ST_OK);
        // The whole 120-unit span is unresolved across the boundary. The
        // determined amount books the xcross segment at the opening price 10:
        //   120 * 10 = 1200.
        // The evidenced range is [1200 (all old at 10), 2400 (all new at 20)]
        // and is reconstructable from xcross units (120) and both prices in the
        // switch response. No amount above the determined floor is signed off.
        check_invoice(result, 1, 2, 1, 10, 120, 1200, 3'b010);
        expect_eq(result[149], 1, "unresolved xcross boundary marks bill partial");

        // Supplementary evidence for the same boundary now arrives and splits
        // the retained xcross segment exactly (40 before, 40 after).
        open_bay(1, 3, 0, 88, 24'hffffff);
        sample(1, 3, 88, 0, 100, `ST_OK);
        sample(1, 3, 88, 1, 140, `ST_OK);
        switch_cmd(1, 3, switch_payload(88, 5, 200, 1, 1), `ST_OK);
        sample(1, 3, 88, 2, 220, `ST_OK);
        // Re-submit the boundary as located evidence; the same meter point now
        // closes the bracket and resolves the range in one accepted command.
        switch_cmd(1, 3, switch_payload(88, 5, 200, 1, 1), `ST_OK);
        query_switch(1, 3, 88, 5, 200);
        expect_eq(result[55:32], 0, "xcross units");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 1, "proven flag");
        transact(`OP_FINISH, 1, 3, 0, `ST_OK);
        // Boundary 200 splits the 120 units into 100 old-side at 10 and 20
        // new-side at 20: 1000 + 400 = 1400, fully determined.
        check_invoice(result, 1, 3, 1, 10, 120, 1400, 3'b000);
        expect_eq(result[149], 0, "supplementary evidence resolves the range");

        // ---------------------------------------------------------------
        // Counter wrap: attribution follows modular meter time, not the
        // numeric rollover. Boundary sits across a 24-bit wrap.
        // ---------------------------------------------------------------
        open_bay(2, 4, 0, 99, 24'hffffff);
        sample(2, 4, 99, 0, 24'hfffff0, `ST_OK);
        // Step wraps by 32 to 16 (mod 2^24). Boundary value 8, sequence 2.
        switch_cmd(2, 4, switch_payload(99, 2, 8, 1, 1), `ST_OK);
        sample(2, 4, 99, 1, 24'hfffff8, `ST_OK); // +8, still before boundary
        sample(2, 4, 99, 2, 8, `ST_OK);          // lands on boundary (wraps)
        query_switch(2, 4, 99, 2, 8);
        expect_eq(result[55:32], 0, "xcross units");
        expect_eq(result[71:56], 20, "new tariff price");
        expect_eq(result[82], 1, "armed flag");
        expect_eq(result[83], 1, "proven flag");
        sample(2, 4, 99, 3, 24, `ST_OK);         // +16 new side
        transact(`OP_FINISH, 2, 4, 0, `ST_OK);
        // Total = 24+16 = 40. Old 24 (0xfffff0->8) at 10 = 240;
        // new 16 at 20 = 320; total 560.
        check_invoice(result, 2, 4, 1, 10, 40, 560, 3'b000);

        // Drain the four posted invoices to keep within the bounded spool.
        invoice_ready = 1;
        while (invoice_valid) begin
            @(posedge clk);
        end
        invoice_ready = 0;

        // ---------------------------------------------------------------
        // Registration before any reading: the point is held until the meter
        // stream confirms it, so no energy is attributed ahead of evidence.
        // ---------------------------------------------------------------
        open_bay(3, 8, 0, 55, 24'hffffff);
        switch_cmd(3, 8, switch_payload(55, 2, 300, 1, 1), `ST_OK);
        query_switch(3, 8, 55, 2, 300);
        expect_eq(result[82], 1, "pre-reading registration arms the transition");
        expect_eq(result[83], 0, "pre-reading registration stays unproven");
        sample(3, 8, 55, 0, 200, `ST_OK);   // first reading, before the point
        sample(3, 8, 55, 1, 250, `ST_OK);   // still before
        sample(3, 8, 55, 2, 300, `ST_OK);   // lands exactly on the point
        query_switch(3, 8, 55, 2, 300);
        expect_eq(result[83], 1, "meter stream later proves the held point");
        expect_eq(result[55:32], 0, "held point never created a cross segment");
        sample(3, 8, 55, 3, 360, `ST_OK);   // new side, +60
        transact(`OP_FINISH, 3, 8, 0, `ST_OK);
        // Total 160: old 100 (200->300) at 10 = 1000, new 60 at 20 = 1200.
        check_invoice(result, 3, 8, 1, 10, 160, 2200, 3'b000);

        // ---------------------------------------------------------------
        // After one reading straddles the boundary, later new-side readings
        // must not move the retained bracket; the cross segment stays fixed.
        // ---------------------------------------------------------------
        invoice_ready = 1;
        while (invoice_valid) begin
            @(posedge clk);
        end
        invoice_ready = 0;
        open_bay(0, 9, 0, 77, 24'hffffff);
        sample(0, 9, 77, 0, 100, `ST_OK);
        sample(0, 9, 77, 1, 140, `ST_OK);
        switch_cmd(0, 9, switch_payload(77, 2, 200, 1, 1), `ST_OK);
        sample(0, 9, 77, 2, 220, `ST_OK);   // straddles boundary 200
        query_switch(0, 9, 77, 2, 200);
        expect_eq(result[55:32], 80, "straddle captured as cross segment");
        sample(0, 9, 77, 3, 260, `ST_OK);   // entirely new side
        sample(0, 9, 77, 4, 300, `ST_OK);   // entirely new side
        query_switch(0, 9, 77, 2, 200);
        expect_eq(result[55:32], 80, "cross segment frozen after new-side steps");
        expect_eq(result[83], 0, "still unproven without boundary evidence");
        transact(`OP_FINISH, 0, 9, 0, `ST_OK);
        // Total 200. Proven new-side units (220->300) = 80, corrected to the
        // new tariff: base 200*10 = 2000 plus 80*(20-10) = 800 -> 2800. The 80
        // cross units stay at the opening price and keep the bill partial;
        // their evidenced upside is another 80*10 = 800 on top.
        check_invoice(result, 0, 9, 1, 10, 200, 2800, 3'b010);
        invoice_ready = 1;
        while (invoice_valid) begin
            @(posedge clk);
        end
        invoice_ready = 0;

        // ---------------------------------------------------------------
        // Rejections: stale trajectory, conflicting same-sequence claim,
        // unknown tariff revision, and switch on an idle berth.
        // ---------------------------------------------------------------
        // Drain invoices posted by the earlier scenarios so the bounded spool
        // cannot stall later closes.
        invoice_ready = 1;
        while (invoice_valid) begin
            @(posedge clk);
        end
        invoice_ready = 0;
        open_bay(0, 20, 0, 77, 24'hffffff);
        sample(0, 20, 77, 0, 100, `ST_OK);
        sample(0, 20, 77, 1, 130, `ST_OK);
        // Same sequence 1 but a different count than the retained reading.
        switch_cmd(0, 20, switch_payload(77, 1, 129, 1, 1), `ST_CONFLICT);
        // Stale sequence pointing at a count that is neither endpoint.
        switch_cmd(0, 20, switch_payload(77, 1, 120, 1, 1), `ST_CONFLICT);
        // Wait: sequence 1 == last sequence, so it is the same-sequence rule.
        // Use an explicitly older sequence with an interior count.
        switch_cmd(0, 20, switch_payload(77, 0, 120, 1, 1), `ST_STALE);
        // Expected revision does not exist.
        switch_cmd(0, 20, switch_payload(77, 3, 130, 0, 9), `ST_EPOCH);
        // No open session on berth 3.
        switch_cmd(3, 9, switch_payload(77, 1, 130, 1, 1), `ST_NO_SESSION);
        // The rejected registrations changed nothing; close the session normally.
        transact(`OP_FINISH, 0, 20, 0, `ST_OK);

        // ---------------------------------------------------------------
        // Export pause on one berth must not block another berth's metering,
        // and an already-presented invoice stays byte-stable and is handed
        // over exactly once.
        // ---------------------------------------------------------------
        // Start from an empty spool so the paused invoice is genuinely the head.
        invoice_ready = 1;
        while (invoice_valid) begin
            @(posedge clk);
        end
        invoice_ready = 0;
        open_bay(0, 21, 0, 77, 24'hffffff);
        sample(0, 21, 77, 0, 100, `ST_OK);
        sample(0, 21, 77, 1, 160, `ST_OK);
        transact(`OP_FINISH, 0, 21, 0, `ST_OK);
        saved_invoice = response_data;
        // Hold the export: invoice_ready stays low; the invoice must persist.
        @(negedge clk);
        expect_eq(invoice_valid, 1, "invoice waits during export pause");
        // Meanwhile confirm usage on a different berth.
        open_bay(1, 22, 0, 88, 24'hffffff);
        sample(1, 22, 88, 0, 50, `ST_OK);
        sample(1, 22, 88, 1, 90, `ST_OK);
        repeat (3) begin
            #1;
            expect_eq(invoice_data, saved_invoice, "paused invoice stays stable");
            @(posedge clk);
            #1;
        end
        transact(`OP_FINISH, 1, 22, 0, `ST_OK);
        // Second invoice queues behind the paused first one.
        expect_eq(invoice_data, saved_invoice, "head unchanged while blocked");
        // Release the paused invoice exactly once.
        ship_invoice(saved_invoice);
        // The second invoice now reaches the front.
        expect_eq(invoice_valid, 1, "queued second invoice becomes visible");
        check_invoice(invoice_data, 1, 22, 1, 10, 40, 400, 3'b000);
        ship_invoice(invoice_data);
        expect_eq(invoice_valid, 0, "both invoices delivered once each");

        $display("PASS switch: exact split, bracketed range, supplementary evidence, wrap, rejection, export independence");
        $finish;
    end
endmodule
