`include "ledger_codes.vh"

// Records one approved tariff transition inside an open session and
// attributes metered energy against the verifiable meter point at which the
// new tariff takes effect.
//
// The block keeps only the two meter counts that bracket the effective
// point: `lo` is the newest retained reading at or before the boundary, `hi`
// the oldest at or after it. When a reading proves the boundary they
// coincide (lo == hi), so the cross energy is zero. Otherwise their modular
// distance is the single cross segment and everything else is a proven leg.
// All quantities are derived from retained counts by 24-bit modular
// subtraction, matching the meter's wrap handling; there are no running
// energy accumulators, which keeps the storage small. A later resubmission
// of the same boundary point is supplementary evidence: it closes the
// bracket and tightens the range. Signed invoices already in the spool are
// never touched.
module rate_switch (
    input wire clk,
    input wire rst,
    input wire [1:0] bay,
    input wire new_session,
    input wire closed,
    input wire sample_write,
    input wire was_seeded,
    input wire [23:0] meter_anchor_count,
    input wire [23:0] meter_last_count,
    input wire [7:0] meter_last_sequence,
    input wire [23:0] observed_count,
    input wire [7:0] observed_sequence,
    input wire [23:0] sample_delta,
    input wire register_switch,
    input wire [23:0] offered_count,
    input wire [7:0] offered_sequence,
    input wire [15:0] new_price,
    input wire [1:0] new_slot,
    input wire [7:0] new_revision,
    output reg [4:0] switch_status,
    output reg armed,
    output reg proven,
    output reg [23:0] old_units,
    output reg [23:0] new_units,
    output reg [23:0] cross_units,
    output reg [15:0] kept_new_price,
    output reg [1:0] kept_slot,
    output reg [7:0] kept_revision,
    output reg [23:0] boundary_count,
    output reg [7:0] boundary_sequence
);
    reg [3:0] armed_flags;
    reg [3:0] proven_flags;
    // Set once a reading has reached or passed the boundary. While set, the
    // bracket is frozen and every later reading is purely new-side.
    reg [3:0] crossed_flags;
    reg [23:0] lo_counts [0:3];
    reg [23:0] hi_counts [0:3];
    reg [23:0] boundary_counts [0:3];
    reg [7:0] boundary_sequences [0:3];
    reg [15:0] new_prices [0:3];
    reg [1:0] slots [0:3];
    reg [7:0] revisions [0:3];

    reg [23:0] lo_count, hi_count, boundary_count_reg;
    reg [7:0] sequence_delta;
    integer i;

    always @* begin
        armed = armed_flags[bay];
        proven = proven_flags[bay];
        lo_count = lo_counts[bay];
        hi_count = hi_counts[bay];
        boundary_count_reg = boundary_counts[bay];
        boundary_count = boundary_count_reg;
        boundary_sequence = boundary_sequences[bay];
        kept_new_price = new_prices[bay];
        kept_slot = slots[bay];
        kept_revision = revisions[bay];

        // Pure geometry from retained counts. old_units carries the proven
        // old leg plus the cross segment (booked at the opening tariff by the
        // top level); new_units is the fully proven new leg.
        cross_units = hi_count - lo_count;
        old_units = hi_count - meter_anchor_count;
        new_units = meter_last_count - hi_count;
    end

    always @* begin
        switch_status = `ST_OK;
        sequence_delta = offered_sequence - meter_last_sequence;

        if (register_switch) begin
            if (!armed_flags[bay]) begin
                if (was_seeded) begin
                    // The point must agree with the verifiable meter stream:
                    // a same-sequence claim must match the retained reading,
                    // and a past point must match a retained endpoint.
                    if (sequence_delta == 8'd0) begin
                        if (offered_count != meter_last_count)
                            switch_status = `ST_CONFLICT;
                    end else if (sequence_delta[7]) begin
                        if (offered_count != meter_last_count &&
                            offered_count != meter_anchor_count)
                            switch_status = `ST_STALE;
                    end
                end
            end else begin
                // Supplementary evidence must name the same effective point.
                if (offered_sequence != boundary_sequences[bay] ||
                    offered_count != boundary_counts[bay]) begin
                    switch_status = `ST_CONFLICT;
                end else if (proven_flags[bay] ||
                             hi_counts[bay] == lo_counts[bay]) begin
                    // Already proven, or no cross segment exists yet: an
                    // identical resubmission changes nothing.
                    switch_status = `ST_RETRY;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            armed_flags <= 0;
            proven_flags <= 0;
            crossed_flags <= 0;
            for (i = 0; i < 4; i = i + 1) begin
                lo_counts[i] <= 0;
                hi_counts[i] <= 0;
                boundary_counts[i] <= 0;
                boundary_sequences[i] <= 0;
                new_prices[i] <= 0;
                slots[i] <= 0;
                revisions[i] <= 0;
            end
        end else if (new_session) begin
            armed_flags[bay] <= 1'b0;
            proven_flags[bay] <= 1'b0;
            crossed_flags[bay] <= 1'b0;
            lo_counts[bay] <= 0;
            hi_counts[bay] <= 0;
            boundary_counts[bay] <= 0;
            boundary_sequences[bay] <= 0;
            new_prices[bay] <= 0;
            slots[bay] <= 0;
            revisions[bay] <= 0;
        end else if (closed) begin
            armed_flags[bay] <= 1'b0;
            proven_flags[bay] <= 1'b0;
            crossed_flags[bay] <= 1'b0;
        end else if (register_switch && switch_status == `ST_OK &&
                     !armed_flags[bay]) begin
            armed_flags[bay] <= 1'b1;
            crossed_flags[bay] <= 1'b0;
            new_prices[bay] <= new_price;
            slots[bay] <= new_slot;
            revisions[bay] <= new_revision;
            boundary_counts[bay] <= offered_count;
            boundary_sequences[bay] <= offered_sequence;
            if (!was_seeded) begin
                // Held until samples confirm; bracket starts on the point.
                proven_flags[bay] <= 1'b0;
                crossed_flags[bay] <= 1'b0;
                lo_counts[bay] <= offered_count;
                hi_counts[bay] <= offered_count;
            end else if (offered_count == meter_anchor_count ||
                         offered_count == meter_last_count) begin
                // A boundary on a retained sample point is fully proven.
                proven_flags[bay] <= 1'b1;
                crossed_flags[bay] <= 1'b1;
                lo_counts[bay] <= offered_count;
                hi_counts[bay] <= offered_count;
            end else if ((offered_count - meter_anchor_count) <
                         (meter_last_count - meter_anchor_count)) begin
                // Interior point of the covered span: bracket it with the
                // retained span endpoints; readings already passed the point.
                proven_flags[bay] <= 1'b0;
                crossed_flags[bay] <= 1'b1;
                lo_counts[bay] <= meter_anchor_count;
                hi_counts[bay] <= meter_last_count;
            end else begin
                // Future point beyond the newest reading: nothing observed is
                // new-side yet; the bracket is anchored at the last reading.
                proven_flags[bay] <= 1'b0;
                crossed_flags[bay] <= 1'b0;
                lo_counts[bay] <= meter_last_count;
                hi_counts[bay] <= meter_last_count;
            end
        end else if (register_switch && switch_status == `ST_OK) begin
            // Supplementary evidence lands exactly on the boundary: collapse
            // the bracket so the whole segment becomes proven.
            proven_flags[bay] <= 1'b1;
            crossed_flags[bay] <= 1'b1;
            lo_counts[bay] <= offered_count;
            hi_counts[bay] <= offered_count;
        end else if (sample_write && was_seeded && armed_flags[bay] &&
                     !proven_flags[bay] && !crossed_flags[bay]) begin
            // Advance the bracket only while the boundary has not been passed.
            // The incoming reading (observed_*) is the post-edge meter value;
            // meter_last_count is the pre-edge anchor of this delta.
            if (observed_count == boundary_count_reg &&
                observed_sequence == boundary_sequences[bay]) begin
                // A retained sample lands exactly on the effective point.
                proven_flags[bay] <= 1'b1;
                crossed_flags[bay] <= 1'b1;
                lo_counts[bay] <= boundary_count_reg;
                hi_counts[bay] <= boundary_count_reg;
            end else if ((boundary_count_reg - meter_last_count) >= sample_delta) begin
                // Entire step remains at or before the boundary.
                lo_counts[bay] <= observed_count;
                if (hi_counts[bay] == lo_counts[bay]) begin
                    hi_counts[bay] <= observed_count;
                end
            end else begin
                // The step straddles the boundary: lo is its old-side start,
                // hi the first retained reading at/after the point. Freeze the
                // bracket here; every later reading is entirely new-side.
                crossed_flags[bay] <= 1'b1;
                lo_counts[bay] <= meter_last_count;
                hi_counts[bay] <= observed_count;
            end
        end
    end
endmodule
