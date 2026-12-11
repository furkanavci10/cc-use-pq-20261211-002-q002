`include "ledger_codes.vh"

module decision_bus (
    input wire [3:0] op,
    input wire [1:0] bay,
    input wire [63:0] request_data,
    input wire well_formed,
    input wire [4:0] rate_status,
    input wire [4:0] rate_lookup_status,
    input wire [7:0] rate_next_revision,
    input wire [7:0] catalog_revision,
    input wire [15:0] catalog_price,
    input wire catalog_enabled,
    input wire [7:0] offered_revision,
    input wire [15:0] offered_price,
    input wire offered_rate_valid,
    input wire [4:0] start_status,
    input wire [4:0] access_status,
    input wire [4:0] instrument_status,
    input wire [4:0] sample_status,
    input wire [4:0] resync_status,
    input wire [4:0] clear_status,
    input wire [4:0] event_read_status,
    input wire [4:0] switch_status,
    input wire switch_armed,
    input wire switch_proven,
    input wire [23:0] switch_cross_units,
    input wire [23:0] switch_boundary_count,
    input wire [7:0] switch_boundary_sequence,
    input wire [15:0] switch_old_price,
    input wire [15:0] switch_new_price,
    input wire [15:0] switch_offered_price,
    input wire [1:0] switch_slot,
    input wire [7:0] switch_revision,
    input wire [115:0] event_record,
    input wire [15:0] diagnostics_epoch,
    input wire [31:0] next_ordinal,
    input wire [23:0] sample_units,
    input wire [7:0] sample_gap,
    input wire sample_wrap,
    input wire cap_report,
    input wire seeded,
    input wire held,
    input wire partial,
    input wire [31:0] units,
    input wire [159:0] invoice_record,
    input wire [159:0] session_view,
    input wire [159:0] meter_view,
    input wire [159:0] charge_view,
    input wire [159:0] totals_view,
    input wire [159:0] account_view,
    output reg [4:0] decision,
    output reg [159:0] answer,
    output reg changes,
    input wire [4:0] policy_status,
    input wire [159:0] policy_view
);
    reg finishing;
    reg cancelling;

    always @* begin
        answer = 0;
        decision = `ST_OK;
        changes = 1'b0;
        finishing = op == `OP_FINISH;
        cancelling = op == `OP_CANCEL;

        if (!well_formed) begin
            decision = `ST_FORMAT;
            changes = 1'b1;
        end else begin
            case (op)
                `OP_RATE_SET: begin
                    decision = rate_status;
                    answer[7:0] = rate_next_revision;
                    answer[23:8] = decision == `ST_OK ? request_data[15:0] : catalog_price;
                    changes = 1'b1;
                end
                `OP_RATE_READ: begin
                    answer[7:0] = catalog_revision;
                    answer[23:8] = catalog_price;
                    answer[24] = catalog_enabled;
                end
                `OP_START: begin
                    decision = start_status;
                    changes = 1'b1;
                    if (decision == `ST_OK) begin
                        answer[7:0] = offered_revision;
                        answer[23:8] = offered_price;
                        answer[55:24] = next_ordinal;
                        answer[57:56] = bay;
                    end
                end
                `OP_SWITCH: begin
                    changes = 1'b1;
                    if (instrument_status != `ST_OK) begin
                        decision = instrument_status;
                    end else if (request_data[63]) begin
                        // Read-only state query: never mutates attribution.
                        decision = switch_armed ? `ST_OK : `ST_NO_SESSION;
                    end else if (rate_lookup_status != `ST_OK) begin
                        decision = rate_lookup_status;
                    end else if (offered_rate_valid && !switch_armed &&
                                 offered_price == switch_old_price) begin
                        decision = `ST_RETRY;
                    end else if (!offered_rate_valid) begin
                        decision = `ST_RATE;
                    end else begin
                        decision = switch_status;
                    end
                    // Compact transition status within the 160-bit response.
                    // On the first registration the stored point updates on
                    // the next edge, so echo the offered boundary directly.
                    answer[23:0] = switch_armed ? switch_boundary_count :
                                                request_data[23:0];
                    answer[31:24] = switch_armed ? switch_boundary_sequence :
                                                  request_data[31:24];
                    answer[55:32] = switch_cross_units;
                    answer[71:56] = switch_armed ? switch_new_price :
                                                switch_offered_price;
                    answer[79:72] = switch_armed ? switch_revision :
                                                  request_data[57:50];
                    answer[81:80] = switch_armed ? switch_slot :
                                                  request_data[49:48];
                    // A successful first registration arms the transition on
                    // this edge, so the response reports the resulting state.
                    answer[82] = switch_armed || decision == `ST_OK;
                    answer[83] = switch_proven;
                end
                `OP_SAMPLE, `OP_RESYNC: begin
                    changes = 1'b1;
                    if (instrument_status != `ST_OK) begin
                        decision = instrument_status;
                    end else if (op == `OP_RESYNC) begin
                        decision = resync_status;
                        if (decision == `ST_OK) begin
                            answer[31:0] = request_data[31:0];
                        end
                    end else begin
                        decision = sample_status;
                        if (decision == `ST_OK) begin
                            answer[23:0] = sample_units;
                            answer[31:24] = sample_gap;
                            answer[32] = sample_wrap;
                            answer[33] = cap_report;
                            answer[34] = !seeded;
                        end
                    end
                end
                `OP_FINISH, `OP_CANCEL: begin
                    changes = 1'b1;
                    if (access_status != `ST_OK) begin
                        decision = access_status;
                    end else if (cancelling && (held || partial || units != 0)) begin
                        decision = `ST_CANCEL;
                    end else if (finishing && !seeded) begin
                        decision = `ST_UNSEEDED;
                    end else begin
                        answer = invoice_record;
                    end
                end
                `OP_SESSION: begin
                    answer = session_view;
                end
                `OP_METER: begin
                    answer = meter_view;
                end
                `OP_CHARGE: begin
                    answer = charge_view;
                end
                `OP_TOTALS: begin
                    answer = totals_view;
                end
                `OP_CLEAR: begin
                    decision = clear_status;
                    answer[15:0] = decision == `ST_OK ? diagnostics_epoch + 1'b1 : diagnostics_epoch;
                end
                `OP_EVENT: begin
                    decision = event_read_status;
                    answer[115:0] = event_record;
                    answer[131:116] = diagnostics_epoch;
                end
                `OP_POLICY: begin
                    answer = policy_view;
                    if (request_data[63]) begin
                        decision = policy_status;
                        changes = 1'b1;
                        if (decision == `ST_OK) begin
                            answer[15:0] = policy_view[15:0] + 1'b1;
                            answer[39:16] = request_data[39:16];
                            answer[63:40] = {1'b0, request_data[62:40]};
                            answer[95:64] = policy_view[95:64] + 1'b1;
                            answer[128] = 1'b1;
                        end
                    end
                end
                `OP_ACCOUNT: begin
                    answer = account_view;
                end
                default: begin
                    decision = `ST_FORMAT;
                    changes = 1'b1;
                end
            endcase
        end
    end
endmodule
