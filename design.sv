
// Package

package request_pkg;
  parameter int NUM_REQUESTERS = 2;
  parameter int NUM_FIFOS      = 2;
  parameter int DATA_WIDTH     = 1;
  parameter int MAX_BURST      = 4;
  localparam int REQ_ID_W  = $clog2(NUM_REQUESTERS);
  localparam int FIFO_ID_W = $clog2(NUM_FIFOS);
  localparam int BURST_W   = $clog2(MAX_BURST);
  typedef struct packed {
    logic [REQ_ID_W-1:0]  requester_id;
    logic [FIFO_ID_W-1:0] fifo_id;
    logic                 rw;
    logic                 data;
    logic [BURST_W-1:0]   burst_len;
  } request_t;
endpackage

import request_pkg::*;

// Credit Manager

module credit_manager #(
    parameter int NUM_REQUESTERS = 2,
    parameter int PRIVATE_CREDIT = 1,
    parameter int SHARED_CREDIT  = 0,
    parameter int NUM_FIFOS      = 2,
    parameter int MAX_BURST      = 4,
    parameter int FIFO_DEPTH     = 4
)(
    input  logic clk,
    input  logic rst,
    input  logic [NUM_REQUESTERS-1:0]  req_valid,
    input  request_pkg::request_t      req_pkt0,
    input  request_pkg::request_t      req_pkt1,
    input  logic                       arb_req_accept,
    input  logic                       arbiter_ready,
    input  logic [NUM_REQUESTERS-1:0]  burst_done,
    input  logic [NUM_REQUESTERS-1:0]  burst_done_shared,
    input  logic [NUM_REQUESTERS-1:0]  burst_done_is_write,
    input  logic [NUM_FIFOS-1:0][$clog2(FIFO_DEPTH+1)-1:0] fifo_count,
    input  logic [NUM_FIFOS-1:0]       fifo_full,
    input  logic [NUM_FIFOS-1:0]       fifo_empty,
    input  logic [request_pkg::BURST_W:0]    burst_done_count,
    input  logic [request_pkg::FIFO_ID_W-1:0] burst_done_fifo_id,
    output logic [NUM_REQUESTERS-1:0]  req_accept,
    output logic [NUM_REQUESTERS-1:0]  credit_available,
    output logic                       arb_req_valid,
    output request_pkg::request_t      arb_req_packet,
    output logic                       arb_used_shared_credit
);
  localparam int PRIV_W  = $clog2(PRIVATE_CREDIT + 1);
  localparam int SHARED_W = (SHARED_CREDIT == 0) ? 1 :
                            $clog2(SHARED_CREDIT + 1);
  localparam int SEL_W   = $clog2(NUM_REQUESTERS);
  localparam int FIFO_CNT_W = $clog2(FIFO_DEPTH + 1); 
  
  logic [PRIV_W-1:0]   private_credit      [NUM_REQUESTERS];
  logic [PRIV_W-1:0]   private_credit_next [NUM_REQUESTERS];
  logic [SHARED_W-1:0] shared_credit;
  logic [SHARED_W-1:0] shared_credit_next;
  
  logic [FIFO_CNT_W-1:0] reserved_writes [NUM_FIFOS];
  logic [FIFO_CNT_W-1:0] reserved_reads  [NUM_FIFOS];

  logic [SEL_W-1:0] sel_id;
  logic sel_valid;
  logic [NUM_REQUESTERS-1:0] fifo_can_service;

  logic [request_pkg::FIFO_ID_W-1:0] arb_sel_fifo_id;
  logic                              arb_sel_rw;
  logic [request_pkg::BURST_W:0]    arb_sel_len;

  logic [NUM_REQUESTERS-1:0] credit_for_sel;
  logic [SEL_W-1:0] cred_rr_ptr;

  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      cred_rr_ptr <= '0;
    end else if (sel_valid && arb_req_accept) begin
      cred_rr_ptr <= (sel_id == SEL_W'(NUM_REQUESTERS - 1)) ? '0 : sel_id + 1'b1;
    end
  end

// new end
  always_comb begin
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1) begin
      logic i_rw;
      logic [request_pkg::FIFO_ID_W-1:0] i_fid;
      logic [request_pkg::BURST_W:0] i_beats;
      logic [FIFO_CNT_W-1:0] eff_space, eff_data;
      int space, data;
      case (i)
        0: begin 
             i_rw = req_pkt0.rw; 
             i_fid = req_pkt0.fifo_id;
             i_beats = req_pkt0.burst_len + 1; 
           end
        1: begin 
             i_rw = req_pkt1.rw; 
             i_fid = req_pkt1.fifo_id;
             i_beats = req_pkt1.burst_len + 1; 
           end
        default: begin i_rw = 1'b0; i_fid = 0; i_beats = 0; end
      endcase
      space = FIFO_DEPTH - fifo_count[i_fid];
      data  = fifo_count[i_fid];
/*      
      eff_space = (space > reserved_writes[i_fid]) ? (space - reserved_writes[i_fid]) : 0;
      eff_data  = (data  > reserved_reads[i_fid])  ? (data  - reserved_reads[i_fid])  : 0;
      
      credit_for_sel[i] = ((private_credit[i] > 0) || (SHARED_CREDIT > 0 && shared_credit > 0));
    end
  end
*/     

      eff_space = (space > reserved_writes[i_fid]) ? (space - reserved_writes[i_fid]) : 0;
      eff_data  = (data  > reserved_reads[i_fid])  ? (data  - reserved_reads[i_fid])  : 0;
      credit_for_sel[i] = (i_rw ? (eff_space >= i_beats) : (eff_data >= i_beats))
                          && ((private_credit[i] > 0) || (SHARED_CREDIT > 0 && shared_credit > 0));
    end
  end

  
  always_comb begin
    int idx;
    sel_valid = 1'b0;
    sel_id    = '0;
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1) begin
      idx = (int'(cred_rr_ptr) + i) % NUM_REQUESTERS;
      if (sel_valid == 1'b0 && req_valid[idx] == 1'b1 && credit_for_sel[idx] == 1'b1) begin
        sel_valid = 1'b1;
        sel_id    = SEL_W'(idx);
      end
    end
  end
  
  assign arb_req_valid = sel_valid;

  always_comb begin
    case (sel_id)
      0: begin 
           arb_req_packet = req_pkt0;
           arb_sel_fifo_id = req_pkt0.fifo_id;
           arb_sel_rw = req_pkt0.rw;
           arb_sel_len = req_pkt0.burst_len;
         end
      1: begin 
           arb_req_packet = req_pkt1;
           arb_sel_fifo_id = req_pkt1.fifo_id;
           arb_sel_rw = req_pkt1.rw;
           arb_sel_len = req_pkt1.burst_len;
         end
      default: begin 
           arb_req_packet = 0;
           arb_sel_fifo_id = 0;
           arb_sel_rw = 0;
           arb_sel_len = 0;
         end
    endcase
  end
  assign arb_used_shared_credit = sel_valid && (private_credit[sel_id] == 0);

  always_comb begin
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1) begin
      logic i_rw;
      logic [request_pkg::FIFO_ID_W-1:0] i_fid;
      logic [request_pkg::BURST_W:0] i_beats;
      logic [FIFO_CNT_W-1:0] eff_space, eff_data;
      int space, data;

      case (i)
        0: begin 
             i_rw = req_pkt0.rw; 
             i_fid = req_pkt0.fifo_id;
             i_beats = req_pkt0.burst_len + 1; 
           end
        1: begin 
             i_rw = req_pkt1.rw; 
             i_fid = req_pkt1.fifo_id;
             i_beats = req_pkt1.burst_len + 1; 
           end
        default: begin i_rw = 1'b0; i_fid = 0; i_beats = 0; end
      endcase
      space = FIFO_DEPTH - fifo_count[i_fid];
      data  = fifo_count[i_fid];
      eff_space = (space > reserved_writes[i_fid]) ? (space - reserved_writes[i_fid]) : 0;
      eff_data  = (data  > reserved_reads[i_fid])  ? (data  - reserved_reads[i_fid])  : 0;
      
      if (sel_valid == 1'b1 && (i != sel_id)) begin
        if (arb_sel_fifo_id == i_fid) begin
          if (arb_sel_rw == 1'b1)
            eff_space = (eff_space > (arb_sel_len + 1)) ? (eff_space - (arb_sel_len + 1)) : 0;
          else
            eff_data  = (eff_data  > (arb_sel_len + 1)) ? (eff_data  - (arb_sel_len + 1)) : 0;
        end
      end
      fifo_can_service[i] = i_rw ? (eff_space >= i_beats) : (eff_data >= i_beats);
    end
  end

  always_comb begin
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1) begin
      credit_available[i] = ((private_credit[i] > 0) || (SHARED_CREDIT > 0 && shared_credit > 0));
      req_accept[i] = sel_valid && arb_req_accept && (sel_id == i);
    end
  end

/*
  always_comb begin
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1) begin
      credit_available[i] = fifo_can_service[i] && ((private_credit[i] > 0) || (SHARED_CREDIT > 0 && shared_credit > 0));
      req_accept[i] = sel_valid && arb_req_accept && (sel_id == i);
    end
  end
*/

  always_comb begin
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1)
      private_credit_next[i] = private_credit[i];
    shared_credit_next = shared_credit;
    for (int i = 0; i < NUM_REQUESTERS; i = i + 1) begin
      if (burst_done[i] == 1'b1) begin
        if ((SHARED_CREDIT > 0) && burst_done_shared[i] == 1'b1)
          shared_credit_next = shared_credit_next + 1;
        else
          private_credit_next[i] = private_credit_next[i] + 1;
      end
      if (sel_valid == 1'b1 && arb_req_accept == 1'b1 && (sel_id == i)) begin
        if (private_credit[i] > 0)
          private_credit_next[i] = private_credit_next[i] - 1;
        else if (SHARED_CREDIT > 0 && shared_credit_next > 0)
          shared_credit_next = shared_credit_next - 1;
      end
    end
  end

  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      for (int i = 0; i < NUM_REQUESTERS; i = i + 1)
        private_credit[i] <= PRIVATE_CREDIT;
      shared_credit <= SHARED_CREDIT;
      for (int i = 0; i < NUM_FIFOS; i = i + 1) begin
        reserved_writes[i] <= 0;
        reserved_reads[i]  <= 0;
      end
    end else begin
      for (int i = 0; i < NUM_REQUESTERS; i = i + 1)
        private_credit[i] <= private_credit_next[i];
      shared_credit <= shared_credit_next;

      for (int f = 0; f < NUM_FIFOS; f = f + 1) begin
        logic [FIFO_CNT_W-1:0] write_inc, write_dec;
        logic [FIFO_CNT_W-1:0] read_inc, read_dec;

        write_inc = (arb_req_accept && arb_sel_rw && (arb_sel_fifo_id == f)) ? (arb_sel_len + 1) : 0;
        read_inc  = (arb_req_accept && !arb_sel_rw && (arb_sel_fifo_id == f)) ? (arb_sel_len + 1) : 0;

        write_dec = 0;
        read_dec  = 0;
        if (burst_done != 0 && (burst_done_fifo_id == f)) begin
          if (burst_done_is_write != 0) write_dec = burst_done_count;
          else                          read_dec  = burst_done_count;
        end

        reserved_writes[f] <= reserved_writes[f] + write_inc - write_dec;
        reserved_reads[f]  <= reserved_reads[f]  + read_inc  - read_dec;
      end
    end
  end
endmodule

// Arbiter

module arbiter #(
    parameter int NUM_REQUESTERS  = 2,
    parameter int NUM_FIFOS       = 2,
    parameter int ARB_QUEUE_DEPTH = 4,
    parameter int FIFO_DEPTH      = 4,
    parameter int WRR_W0          = 2,
    parameter int WRR_W1          = 1,
    parameter int FIFO_CNT_W      = $clog2(FIFO_DEPTH+1),
    parameter int TAG_W           = $clog2(ARB_QUEUE_DEPTH * 2)
)(
    input  logic clk,
    input  logic rst,
    input  logic [1:0]                        mode,
    input  logic                              arb_req_valid,
    input  request_pkg::request_t             arb_req_packet,
    input  logic                              arb_used_shared_credit,
    output logic                              arb_req_accept,
    output logic                              arbiter_ready,
    input  logic [NUM_FIFOS-1:0]              fifo_empty,
    input  logic [NUM_FIFOS-1:0]              fifo_full,
    input  logic [NUM_FIFOS-1:0][FIFO_CNT_W-1:0] fifo_count,
    output logic [NUM_REQUESTERS-1:0]         burst_done,
    output logic [NUM_REQUESTERS-1:0]         burst_done_shared,
    output logic [NUM_REQUESTERS-1:0]         burst_done_is_write,
    output logic [request_pkg::FIFO_ID_W-1:0] fifo_id,
    output logic                              fifo_write,
    output logic                              fifo_read,
    output logic                              fifo_data,
    output logic                              grant_valid,
    output logic [request_pkg::REQ_ID_W-1:0]  grant_requester_id,
    output logic [request_pkg::FIFO_ID_W-1:0] grant_fifo_id,
    output logic                              grant_rw,
    output logic [TAG_W-1:0]                  accept_tag,
    output logic [TAG_W-1:0]                  burst_done_tag,
    output logic [TAG_W-1:0]                  grant_tag,
    output logic [request_pkg::BURST_W:0]     burst_done_count,
    output logic [request_pkg::FIFO_ID_W-1:0] burst_done_fifo_id
);

  localparam int PTR_W   = $clog2(ARB_QUEUE_DEPTH);
  localparam int BURST_W = request_pkg::BURST_W;
  localparam int CNT_W   = PTR_W + 1;

  localparam int MAX_WRR_WEIGHT = (WRR_W0 > WRR_W1) ? WRR_W0 : WRR_W1;
  localparam int WGT_W = (MAX_WRR_WEIGHT == 0) ? 1 : $clog2(MAX_WRR_WEIGHT + 1);

  function automatic int wrr_weight(input int rid);
    case (rid)
      0:       wrr_weight = WRR_W0;
      1:       wrr_weight = WRR_W1;
      default: wrr_weight = 1;
    endcase
  endfunction

  logic [request_pkg::REQ_ID_W-1:0]   requester_id_q    [ARB_QUEUE_DEPTH];
  logic [request_pkg::FIFO_ID_W-1:0]  fifo_id_q         [ARB_QUEUE_DEPTH];
  logic                                rw_q              [ARB_QUEUE_DEPTH];
  logic                                data_q            [ARB_QUEUE_DEPTH];
  
  logic [BURST_W:0]                    remaining_beats   [ARB_QUEUE_DEPTH];
  logic [BURST_W:0]                    original_beats    [ARB_QUEUE_DEPTH];
  logic                                used_shared_credit[ARB_QUEUE_DEPTH];
  logic                                valid             [ARB_QUEUE_DEPTH];

  logic [TAG_W-1:0]                    entry_tag         [ARB_QUEUE_DEPTH];
  logic [TAG_W-1:0]                    tag_counter;
  logic [CNT_W-1:0]                    entry_count;
  logic [WGT_W-1:0]                    wrr_count         [NUM_REQUESTERS];

  logic                                grant_active;
  logic [PTR_W-1:0]                    current_grant_ptr;
  logic [PTR_W-1:0]                    rr_ptr;
  logic [PTR_W-1:0]                    rd_ptr;

  assign arbiter_ready = (entry_count < CNT_W'(ARB_QUEUE_DEPTH));
  assign arb_req_accept = arb_req_valid && arbiter_ready;
  assign accept_tag = tag_counter;

  logic burst_completing;
  logic [request_pkg::REQ_ID_W-1:0] completing_req_id;

  assign burst_completing = grant_active && grant_valid && (remaining_beats[current_grant_ptr] == 1);
  assign completing_req_id = requester_id_q[current_grant_ptr];

  assign burst_done_count = original_beats[current_grant_ptr];
  assign burst_done_fifo_id = fifo_id_q[current_grant_ptr];
  assign grant_tag = entry_tag[current_grant_ptr];

  logic [CNT_W-1:0] entry_count_next;

  always_comb begin
    entry_count_next = entry_count;

    if (arb_req_accept)
      entry_count_next = entry_count_next + CNT_W'(1);

    if (burst_completing)
      entry_count_next = entry_count_next - CNT_W'(1);
  end

  int i;
  int idx;
  int rr_idx;
  int wrr_idx;
  int wrr_rid;

  int beats;
  int space;
  int data;

  int rr_beats;
  int rr_space;
  int rr_data;

  int wrr_beats;
  int wrr_space_v;
  int wrr_data_v;

  logic fcfs_eligible;
  logic rr_eligible;
  logic wrr_eligible;

  logic              fcfs_found;
  logic [PTR_W-1:0]  fcfs_grant_ptr;
  logic [TAG_W-1:0]  fcfs_best_tag;

  always_comb begin
    fcfs_found     = 1'b0;
    fcfs_grant_ptr = '0;
    fcfs_best_tag  = '1;

    for (i = 0; i < ARB_QUEUE_DEPTH; i++) begin

      idx = i;

      beats = 0;
      space = 0;
      data  = 0;

      fcfs_eligible = 1'b0;

      if (valid[idx]) begin

        beats = remaining_beats[idx];

        if (rw_q[idx]) begin
          space         = FIFO_DEPTH - fifo_count[fifo_id_q[idx]];
          fcfs_eligible = (space >= beats);
        end
        else begin
          data          = fifo_count[fifo_id_q[idx]];
          fcfs_eligible = (data >= beats);
        end

        if (fcfs_eligible && (entry_tag[idx] < fcfs_best_tag)) begin
          fcfs_found     = 1'b1;
          fcfs_grant_ptr = PTR_W'(idx);
          fcfs_best_tag  = entry_tag[idx];
        end
      end
    end
  end
  
  logic [request_pkg::REQ_ID_W-1:0] rr_next_requester;
  logic              rr_found;
  logic [PTR_W-1:0]  rr_grant_ptr;
  logic              rr_found_pref;
  logic [PTR_W-1:0]  rr_grant_ptr_pref;
  logic [TAG_W-1:0]  rr_best_tag_pref;
  logic              rr_found_fb;
  logic [PTR_W-1:0]  rr_grant_ptr_fb;
  logic [TAG_W-1:0]  rr_best_tag_fb;

  always_comb begin
    rr_found_pref     = 1'b0;
    rr_grant_ptr_pref = '0;
    rr_best_tag_pref  = '1;
    rr_found_fb       = 1'b0;
    rr_grant_ptr_fb   = '0;
    rr_best_tag_fb    = '1;

    for (i = 0; i < ARB_QUEUE_DEPTH; i++) begin
      idx        = i;
      rr_beats   = 0;
      rr_space   = 0;
      rr_data    = 0;
      rr_eligible = 1'b0;

      if (valid[idx]) begin
        rr_beats = remaining_beats[idx];
        if (rw_q[idx]) begin
          rr_space    = FIFO_DEPTH - fifo_count[fifo_id_q[idx]];
          rr_eligible = (rr_space >= rr_beats);
        end else begin
          rr_data     = fifo_count[fifo_id_q[idx]];
          rr_eligible = (rr_data >= rr_beats);
        end

        if (rr_eligible) begin
          if (requester_id_q[idx] == rr_next_requester) begin
            if (entry_tag[idx] < rr_best_tag_pref) begin
              rr_found_pref     = 1'b1;
              rr_grant_ptr_pref = PTR_W'(idx);
              rr_best_tag_pref  = entry_tag[idx];
            end
          end
          if (entry_tag[idx] < rr_best_tag_fb) begin
            rr_found_fb     = 1'b1;
            rr_grant_ptr_fb = PTR_W'(idx);
            rr_best_tag_fb  = entry_tag[idx];
          end
        end
      end
    end

    if (rr_found_pref) begin
      rr_found     = 1'b1;
      rr_grant_ptr = rr_grant_ptr_pref;
    end else if (rr_found_fb) begin
      rr_found     = 1'b1;
      rr_grant_ptr = rr_grant_ptr_fb;
    end else begin
      rr_found     = 1'b0;
      rr_grant_ptr = '0;
    end
  end
  
  logic              wrr_found;
  logic [PTR_W-1:0]  wrr_grant_ptr;
  logic [TAG_W-1:0]  wrr_best_tag;

  logic              wrr_fb_found;       
  logic [PTR_W-1:0]  wrr_fb_grant_ptr;   
  logic [TAG_W-1:0]  wrr_fb_best_tag;

  logic              any_waiting;

  always_comb begin
    wrr_found        = 1'b0;
    wrr_grant_ptr    = '0;
    wrr_best_tag     = '1;
    
    wrr_fb_found     = 1'b0;
    wrr_fb_grant_ptr = '0;
    wrr_fb_best_tag  = '1;
    
    any_waiting      = 1'b0;

    for (i = 0; i < ARB_QUEUE_DEPTH; i++) begin
      
      idx = i; 
      wrr_rid = int'(requester_id_q[idx]);

      wrr_beats    = 0;
      wrr_space_v  = 0;
      wrr_data_v   = 0;
      wrr_eligible = 1'b0;

      if (valid[idx]) begin
        wrr_beats = remaining_beats[idx];

        if (rw_q[idx]) begin
          wrr_space_v  = FIFO_DEPTH - fifo_count[fifo_id_q[idx]];
          wrr_eligible = (wrr_space_v >= wrr_beats);
        end
        else begin
          wrr_data_v   = fifo_count[fifo_id_q[idx]];
          wrr_eligible = (wrr_data_v >= wrr_beats);
        end

        if (wrr_eligible) begin
          any_waiting = 1'b1;

          if (wrr_count[wrr_rid] < WGT_W'(wrr_weight(wrr_rid))) begin
            if (entry_tag[idx] < wrr_best_tag) begin
              wrr_found     = 1'b1;
              wrr_grant_ptr = PTR_W'(idx);
              wrr_best_tag  = entry_tag[idx];
            end
          end
          
          if (entry_tag[idx] < wrr_fb_best_tag) begin
            wrr_fb_found     = 1'b1;
            wrr_fb_grant_ptr = PTR_W'(idx);
            wrr_fb_best_tag  = entry_tag[idx];
          end
        end
      end
    end
  end

logic wrr_window_done;

  assign wrr_window_done =
      (mode == 2'd2) &&
      !grant_active &&
      !wrr_found &&
      any_waiting;

  logic              next_found;
  logic [PTR_W-1:0]  next_grant_ptr;

  always_comb begin
    case (mode)
      2'd0: begin
        next_found     = fcfs_found;
        next_grant_ptr = fcfs_grant_ptr;
      end
      2'd1: begin
        next_found     = rr_found;
        next_grant_ptr = rr_grant_ptr;
      end
      2'd2: begin
        next_found     = wrr_found | wrr_fb_found;
        next_grant_ptr = wrr_found ? wrr_grant_ptr : wrr_fb_grant_ptr;
      end
      default: begin
        next_found     = fcfs_found;
        next_grant_ptr = fcfs_grant_ptr;
      end
    endcase
  end

  logic [request_pkg::REQ_ID_W-1:0] wrr_winner_rid;
  assign wrr_winner_rid = requester_id_q[next_grant_ptr];

  always_comb begin

    fifo_write         = 1'b0;
    fifo_read          = 1'b0;
    fifo_data          = 1'b0;

    fifo_id            = '0;

    grant_valid        = 1'b0;

    grant_requester_id = '0;
    grant_fifo_id      = '0;
    grant_rw           = 1'b0;

    if (grant_active) begin

      fifo_id            = fifo_id_q[current_grant_ptr];
      fifo_data          = data_q[current_grant_ptr];

      grant_requester_id = requester_id_q[current_grant_ptr];
      grant_fifo_id      = fifo_id_q[current_grant_ptr];

      grant_rw           = rw_q[current_grant_ptr];

      if (rw_q[current_grant_ptr]) begin

        if (!fifo_full[fifo_id]) begin
          fifo_write = 1'b1;
          grant_valid = 1'b1;
        end

      end
      else begin

        if (!fifo_empty[fifo_id]) begin
          fifo_read = 1'b1;
          grant_valid = 1'b1;
        end

      end
    end
  end
  
  logic [PTR_W-1:0] next_free_idx;

  always_comb begin
    next_free_idx = '0;
    for (int k = ARB_QUEUE_DEPTH - 1; k >= 0; k--) begin
      if (!valid[k]) begin
        next_free_idx = PTR_W'(k);
      end
    end
  end

  always_ff @(posedge clk or posedge rst) begin

    if (rst) begin

      entry_count         <= '0;

      grant_active        <= 1'b0;
      current_grant_ptr   <= '0;

      rr_ptr              <= '0;
      rd_ptr              <= '0;
      rr_next_requester <= '0;

      burst_done          <= '0;
      burst_done_shared   <= '0;
      burst_done_is_write <= '0;

      tag_counter <= TAG_W'(1);
      burst_done_tag      <= '0;

      for (int k = 0; k < ARB_QUEUE_DEPTH; k++) begin
        valid[k]              <= 1'b0;
        remaining_beats[k]    <= '0;
        original_beats[k]     <= '0;
        used_shared_credit[k] <= 1'b0;
        rw_q[k]               <= 1'b0;
        requester_id_q[k]     <= '0;
        fifo_id_q[k]          <= '0;
        data_q[k]             <= 1'b0;
        entry_tag[k]          <= '0;
      end

      for (int k = 0; k < NUM_REQUESTERS; k++)
        wrr_count[k] <= '0;

    end
    else begin

      burst_done          <= '0;
      burst_done_shared   <= '0;
      burst_done_is_write <= '0;
      
      if (arb_req_accept) begin

        requester_id_q[next_free_idx]     <= arb_req_packet.requester_id;
        fifo_id_q[next_free_idx]          <= arb_req_packet.fifo_id;

        rw_q[next_free_idx]               <= arb_req_packet.rw;
        data_q[next_free_idx]             <= arb_req_packet.data;

        remaining_beats[next_free_idx]    <= {1'b0, arb_req_packet.burst_len} + 1'b1;

        original_beats[next_free_idx]     <= {1'b0, arb_req_packet.burst_len} + 1'b1;

        used_shared_credit[next_free_idx] <= arb_used_shared_credit;

        valid[next_free_idx]              <= 1'b1;

        entry_tag[next_free_idx]          <= tag_counter;

        tag_counter                       <= tag_counter + TAG_W'(1);
      end

      if (grant_active) begin

        if (grant_valid) begin

          remaining_beats[current_grant_ptr] <=
              remaining_beats[current_grant_ptr] - 1'b1;

          if (burst_completing) begin

            burst_done[completing_req_id] <= 1'b1;

            burst_done_shared[completing_req_id] <=
                used_shared_credit[current_grant_ptr];

            burst_done_is_write[completing_req_id] <=
                rw_q[current_grant_ptr];

            burst_done_tag <=
                entry_tag[current_grant_ptr];

            valid[current_grant_ptr] <= 1'b0;

            grant_active <= 1'b0;

            rr_ptr <= (current_grant_ptr == PTR_W'(ARB_QUEUE_DEPTH - 1)) ? '0 : current_grant_ptr + PTR_W'(1);
            
          end
        end
      end
      
else begin

        if (wrr_window_done) begin
          for (int k = 0; k < NUM_REQUESTERS; k++)
            wrr_count[k] <= '0;
        end
        
        if (next_found) begin

          current_grant_ptr <= next_grant_ptr;
          grant_active      <= 1'b1;
          
          if (mode == 2'd1) begin
            if (rr_found_pref)
              rr_next_requester <= (rr_next_requester == 
              request_pkg::REQ_ID_W'(NUM_REQUESTERS - 1)) ? '0 : 
              rr_next_requester + request_pkg::REQ_ID_W'(1);
          end

          if (mode == 2'd2) begin
            if (wrr_window_done)
              wrr_count[wrr_winner_rid] <= WGT_W'(1);
            else
              wrr_count[wrr_winner_rid] <= wrr_count[wrr_winner_rid] + WGT_W'(1);
          end
        end
      end

      if (!valid[rd_ptr] &&
          entry_count_next != 0) begin
        rd_ptr <= rd_ptr + 1'b1;
      end

      entry_count <= entry_count_next;
    end
  end

endmodule

// FIFO

module fifo #(
    parameter int FIFO_DEPTH = 1,
    parameter int DATA_WIDTH = 1
)(
    input  logic clk,
    input  logic rst,
    input  logic write_en,
    input  logic read_en,
    input  logic [DATA_WIDTH-1:0] data_in,
    output logic [DATA_WIDTH-1:0] data_out,
    output logic full,
    output logic empty,
    output logic [$clog2(FIFO_DEPTH+1)-1:0] count 
);
  localparam int ADDR_W = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH) : 1;
  localparam int CNT_W  = ADDR_W + 1;

  logic [DATA_WIDTH-1:0] mem [FIFO_DEPTH];
  logic [ADDR_W-1:0] wr_ptr;
  logic [ADDR_W-1:0] rd_ptr;

  assign full     = (count == CNT_W'(FIFO_DEPTH));
  assign empty    = (count == '0);
  assign data_out = mem[rd_ptr];

  always_ff @(posedge clk or posedge rst) begin
    if (rst) begin
      wr_ptr <= '0;
      rd_ptr <= '0;
      count  <= '0;
    end else begin
      if (write_en && !full) begin
        mem[wr_ptr] <= data_in;
        wr_ptr <= (wr_ptr == ADDR_W'(FIFO_DEPTH - 1)) ? '0 : wr_ptr + 1'b1;
      end
      if (read_en && !empty)
        rd_ptr <= (rd_ptr == ADDR_W'(FIFO_DEPTH - 1)) ? '0 : rd_ptr + 1'b1;
      case ({write_en && !full, read_en && !empty})
        2'b10:   count <= count + 1'b1;
        2'b01:   count <= count - 1'b1;
        default: ;
      endcase
    end
  end
endmodule

// Top

module top #(
    parameter int NUM_REQUESTERS  = request_pkg::NUM_REQUESTERS,
    parameter int NUM_FIFOS       = request_pkg::NUM_FIFOS,
    parameter int FIFO_DEPTH      = 4,
    parameter int DATA_WIDTH      = 1,
    parameter int PRIVATE_CREDIT  = 2,
    parameter int SHARED_CREDIT   = 0,
    parameter int ARB_QUEUE_DEPTH = 4,
    parameter int TAG_W           = $clog2(ARB_QUEUE_DEPTH * 2),
    parameter int FIFO_CNT_W      = $clog2(FIFO_DEPTH+1)
)(
    input  logic clk,
    input  logic rst,
    input  logic [1:0]                                mode,
    input  logic [NUM_REQUESTERS-1:0]                 req_valid,
    input  logic [NUM_REQUESTERS-1:0][7:0]            req_packet,
    output logic [NUM_REQUESTERS-1:0]                 req_accept,
    output logic [NUM_REQUESTERS-1:0]                 credit_available,
    output logic                                      grant_valid,
    output logic [request_pkg::REQ_ID_W-1:0]          grant_requester_id,
    output logic [request_pkg::FIFO_ID_W-1:0]         grant_fifo_id,
    output logic                                      grant_rw,
    output logic [NUM_FIFOS-1:0]                      fifo_full_out,
    output logic [NUM_FIFOS-1:0]                      fifo_empty_out,
    output logic [NUM_FIFOS-1:0][FIFO_CNT_W-1:0]      fifo_count_out,
    output logic [TAG_W-1:0]                          accept_tag,
    output logic [TAG_W-1:0]                          burst_done_tag,
    output logic [TAG_W-1:0] grant_tag,
    output logic [NUM_REQUESTERS-1:0]                 burst_done,
    output logic arb_req_accept_out
);
  logic                       arb_req_valid;
  request_pkg::request_t      arb_req_packet;
  logic                       arb_used_shared_credit;
  logic                       arb_req_accept;
  logic                       arbiter_ready;
  logic [NUM_REQUESTERS-1:0]  burst_done_shared;
  logic [NUM_REQUESTERS-1:0]  burst_done_is_write;
  logic [request_pkg::FIFO_ID_W-1:0] fifo_id;
  logic                       fifo_write;
  logic                       fifo_read;
  logic                       fifo_data;
  logic [NUM_FIFOS-1:0]       fifo_full;
  logic [NUM_FIFOS-1:0]       fifo_empty;
  logic [NUM_FIFOS-1:0][FIFO_CNT_W-1:0] fifo_count;
  logic [NUM_FIFOS-1:0]       write_en;
  logic [NUM_FIFOS-1:0]       read_en;
  logic [DATA_WIDTH-1:0]      fifo_data_out [NUM_FIFOS];
  logic [request_pkg::BURST_W:0]     burst_done_count;
  logic [request_pkg::FIFO_ID_W-1:0] burst_done_fifo_id;
  
  request_pkg::request_t req_pkt0, req_pkt1;
  assign req_pkt0 = req_packet[0];
  assign req_pkt1 = req_packet[1];
  
  assign arb_req_accept_out = arb_req_accept;
  
  credit_manager #(
    .NUM_REQUESTERS(NUM_REQUESTERS),
    .PRIVATE_CREDIT(PRIVATE_CREDIT),
    .SHARED_CREDIT (SHARED_CREDIT),
    .NUM_FIFOS     (NUM_FIFOS),
    .MAX_BURST     (4),
    .FIFO_DEPTH    (FIFO_DEPTH)
  ) u_credit_manager (
    .clk                   (clk),
    .rst                   (rst),
    .req_valid             (req_valid),
    .req_pkt0              (req_pkt0),
    .req_pkt1              (req_pkt1),
    .arb_req_accept        (arb_req_accept),
    .arbiter_ready         (arbiter_ready),
    .burst_done            (burst_done),
    .burst_done_shared     (burst_done_shared),
    .burst_done_is_write   (burst_done_is_write),
    .fifo_count            (fifo_count),
    .fifo_full             (fifo_full),
    .fifo_empty            (fifo_empty),
    .burst_done_count      (burst_done_count),
    .burst_done_fifo_id    (burst_done_fifo_id),
    .req_accept            (req_accept),
    .credit_available      (credit_available),
    .arb_req_valid         (arb_req_valid),
    .arb_req_packet        (arb_req_packet),
    .arb_used_shared_credit(arb_used_shared_credit)
  );
  
  arbiter #(
    .NUM_REQUESTERS (NUM_REQUESTERS),
    .NUM_FIFOS      (NUM_FIFOS),
    .ARB_QUEUE_DEPTH(ARB_QUEUE_DEPTH),
    .FIFO_DEPTH     (FIFO_DEPTH),
    .FIFO_CNT_W     (FIFO_CNT_W),
    .WRR_W0         (1),
    .WRR_W1         (1),
    .TAG_W          (TAG_W)
  ) u_arbiter (
    .clk                   (clk),
    .rst                   (rst),
    .mode                  (mode),
    .arb_req_valid         (arb_req_valid),
    .arb_req_packet        (arb_req_packet),
    .arb_used_shared_credit(arb_used_shared_credit),
    .arb_req_accept        (arb_req_accept),
    .arbiter_ready         (arbiter_ready),
    .fifo_empty            (fifo_empty),
    .fifo_full             (fifo_full),
    .fifo_count            (fifo_count),
    .burst_done            (burst_done),
    .burst_done_shared     (burst_done_shared),
    .burst_done_is_write   (burst_done_is_write),
    .accept_tag            (accept_tag),
    .burst_done_tag        (burst_done_tag),
    .grant_tag             (grant_tag),
    .burst_done_count      (burst_done_count),
    .burst_done_fifo_id    (burst_done_fifo_id),
    .fifo_id               (fifo_id),
    .fifo_write            (fifo_write),
    .fifo_read             (fifo_read),
    .fifo_data             (fifo_data),
    .grant_valid           (grant_valid),
    .grant_requester_id    (grant_requester_id),
    .grant_fifo_id         (grant_fifo_id),
    .grant_rw              (grant_rw)
  );
  
  always_comb begin
    for (int i = 0; i < NUM_FIFOS; i++) begin
      write_en[i] = 1'b0;
      read_en[i]  = 1'b0;
    end
    if (fifo_write) write_en[fifo_id] = 1'b1;
    if (fifo_read)  read_en[fifo_id]  = 1'b1;
  end
  
  assign fifo_full_out  = fifo_full;
  assign fifo_empty_out = fifo_empty;
  assign fifo_count_out = fifo_count;
  
  generate
    for (genvar i = 0; i < NUM_FIFOS; i++) begin : FIFOS
      fifo #(
        .FIFO_DEPTH(FIFO_DEPTH),
        .DATA_WIDTH(DATA_WIDTH)
      ) u_fifo (
        .clk      (clk),
        .rst      (rst),
        .write_en (write_en[i]),
        .read_en  (read_en[i]),
        .data_in  (fifo_data),
        .data_out (fifo_data_out[i]),
        .full     (fifo_full[i]),
        .empty    (fifo_empty[i]),
        .count    (fifo_count[i])
      );
    end
  endgenerate
endmodule

// top formal wrapper

module top_formal_wrapper (
    input  logic clk,
    input  logic rst,
    input  logic [1:0] mode,
    input  logic [1:0]  req_valid,
    input  logic [0:0]  rid0, rid1,
    input  logic [0:0]  fid0, fid1,
    input  logic        rw0,  rw1,
    input  logic        dat0, dat1,
    input  logic [1:0]  bst0, bst1,
    input logic        f_watch_en
);

  localparam int NUM_REQUESTERS  = 2;
  localparam int NUM_FIFOS       = 2;
  localparam int FIFO_DEPTH      = 8;

  localparam int PRIVATE_CREDIT  = 2;
  localparam int SHARED_CREDIT   = 0;
  localparam int ARB_QUEUE_DEPTH = 4;

  localparam int FIFO_CNT_W      = $clog2(FIFO_DEPTH + 1);
  
  localparam int TAG_W = $clog2(ARB_QUEUE_DEPTH * 5);

  logic [1:0][7:0] req_packet;
  assign req_packet[0] = {rid0, fid0, rw0, dat0, bst0};
  assign req_packet[1] = {rid1, fid1, rw1, dat1, bst1};

  logic [1:0] req_accept;
  logic [1:0] credit_available;

  logic grant_valid;
  logic [request_pkg::REQ_ID_W-1:0]  grant_requester_id;
  logic [request_pkg::FIFO_ID_W-1:0] grant_fifo_id;
  logic grant_rw;

  logic [1:0] fifo_full;
  logic [1:0] fifo_empty;

  logic [NUM_FIFOS-1:0][FIFO_CNT_W-1:0] fifo_count;

  logic [TAG_W-1:0] accept_tag;
  logic [TAG_W-1:0] burst_done_tag;
  logic [NUM_REQUESTERS-1:0] burst_done;
  
  logic arb_req_accept_out;

  logic [TAG_W-1:0] grant_tag;

  logic [1:0] rw;
  assign rw = {rw1, rw0};

  top #(
    .NUM_REQUESTERS(NUM_REQUESTERS),
    .NUM_FIFOS(NUM_FIFOS),
    .FIFO_DEPTH(FIFO_DEPTH),
    .PRIVATE_CREDIT(PRIVATE_CREDIT),
    .SHARED_CREDIT(SHARED_CREDIT),
    .ARB_QUEUE_DEPTH(ARB_QUEUE_DEPTH),
    .TAG_W(TAG_W)
  ) u_top (
    .clk                (clk),
    .rst                (rst),
    .mode               (mode),
    .req_valid          (req_valid),
    .req_packet         (req_packet),
    .req_accept         (req_accept),
    .credit_available   (credit_available),
    .grant_valid        (grant_valid),
    .grant_requester_id (grant_requester_id),
    .grant_fifo_id      (grant_fifo_id),
    .grant_rw           (grant_rw),
    .fifo_full_out      (fifo_full),
    .fifo_empty_out     (fifo_empty),
    .fifo_count_out     (fifo_count),
    .accept_tag         (accept_tag),
    .burst_done_tag     (burst_done_tag),
    .grant_tag          (grant_tag),
    .burst_done         (burst_done),
    .arb_req_accept_out (arb_req_accept_out)
  );

`ifdef FORMAL

  logic f_past_valid;
  initial f_past_valid = 0;

  always @(posedge clk)
    f_past_valid <= 1;

  always @(posedge clk) begin
    if (!f_past_valid)
      assume(rst == 1'b1);
    else
      assume(rst == 1'b0);
  end

`ifdef MODE_FCFS
  localparam int FORMAL_MODE    = 0;
  localparam int DEADLOCK_BOUND = 5;
`elsif MODE_RR
  localparam int FORMAL_MODE    = 1;
  localparam int DEADLOCK_BOUND = 5;
`elsif MODE_WRR
  localparam int FORMAL_MODE    = 2;
  localparam int DEADLOCK_BOUND = 5;
`endif

  localparam int MAX_LATENCY = 10;

always @(posedge clk)
  if (f_past_valid && !rst)
    assume(mode == FORMAL_MODE[1:0]);

  logic [FIFO_CNT_W:0] pending_writes [NUM_FIFOS];
  logic [FIFO_CNT_W:0] pending_reads  [NUM_FIFOS];

always_ff @(posedge clk) begin
  for (int f = 0; f < NUM_FIFOS; f++) begin

    logic [FIFO_CNT_W:0] next_pw;
    logic [FIFO_CNT_W:0] next_pr;

    next_pw = pending_writes[f];
    next_pr = pending_reads[f];

    if (rst || !f_past_valid) begin
      pending_writes[f] <= '0;
      pending_reads[f]  <= '0;
    end
    else begin

      if (req_accept[0] && (fid0 == f)) begin
        if (rw0)
          next_pw = next_pw + ({1'b0, bst0} + 1'b1);
        else
          next_pr = next_pr + ({1'b0, bst0} + 1'b1);
      end

      if (req_accept[1] && (fid1 == f)) begin
        if (rw1)
          next_pw = next_pw + ({1'b0, bst1} + 1'b1);
        else
          next_pr = next_pr + ({1'b0, bst1} + 1'b1);
      end

      if (grant_valid && (grant_fifo_id == f)) begin
        if (grant_rw)
          next_pw = next_pw - 1'b1;
        else
          next_pr = next_pr - 1'b1;
      end

      pending_writes[f] <= next_pw;
      pending_reads[f]  <= next_pr;

    end
  end
end

  logic [FIFO_CNT_W+1:0] effective_used0;
  logic [FIFO_CNT_W+1:0] effective_used1;

  logic [FIFO_CNT_W+1:0] effective_free0;
  logic [FIFO_CNT_W+1:0] effective_free1;

  always_comb begin
    effective_used0 = fifo_count[fid0] + pending_writes[fid0] - pending_reads[fid0];
    effective_used1 = fifo_count[fid1] + pending_writes[fid1] - pending_reads[fid1];

    effective_free0 = FIFO_DEPTH - effective_used0;
    effective_free1 = FIFO_DEPTH - effective_used1;

    if (f_past_valid && !rst) begin

      if (req_valid[0]) begin
        if (rw0)
          assume(effective_free0 >= ({1'b0, bst0} + 1'b1));
        else
          assume(effective_used0 >= ({1'b0, bst0} + 1'b1));
      end

      if (req_valid[1]) begin
        if (rw1)
          assume(effective_free1 >= ({1'b0, bst1} + 1'b1));
        else
          assume(effective_used1 >= ({1'b0, bst1} + 1'b1));
      end

    end
  end
  
always @(posedge clk) begin
  if (f_past_valid && !rst) begin

    assume(req_valid == 2'b11 || req_valid == 2'b01 || req_valid == 2'b10);
    //assume(req_valid == 2'b11);
    assume(rid0 == 1'd0);
    assume(rid1 == 1'd1);

    if (!(req_valid[0] && !req_accept[0])) begin
      //assume(bst0 == 2'd0 || bst0 == 2'd1 || bst0 == 2'd2);
      assume(bst0 == 2'd0 || bst0 == 2'd1);
      //assume(bst0 == 2'd0);
      assume(dat0 == 1'b0);
    end

    if (!(req_valid[1] && !req_accept[1])) begin
      //assume(bst1 == 2'd0 || bst1 == 2'd1 || bst1 == 2'd2);
      assume(bst1 == 2'd0 || bst1 == 2'd1);
      //assume(bst1 == 2'd0);
      assume(dat1 == 1'b0);
    end

    if (req_valid[0] && !req_accept[0]) begin
      assume($stable(fid0));
      assume($stable(rw0));
      assume($stable(dat0));
      assume($stable(bst0));
    end

    if (req_valid[1] && !req_accept[1]) begin
      assume($stable(fid1));
      assume($stable(rw1));
      assume($stable(dat1));
      assume($stable(bst1));
    end
    
if ($past(req_valid[0] && !req_accept[0]))
  assume(req_valid[0]);

if ($past(req_valid[1] && !req_accept[1]))
  assume(req_valid[1]);

  end
end

//`define DEADLOCK
`define LATENCY
//`define ADMISSION_LATENCY
//`define TOTAL_LATENCY
  
`ifdef LATENCY

  localparam int LATENCY_W = $clog2(MAX_LATENCY + 2);
(* keep *) logic                 f_watch_armed;
(* keep *) logic                 f_watch_done;
(* keep *) logic [TAG_W-1:0]     f_watch_tag;
(* keep *) logic [LATENCY_W-1:0] f_watch_age;

  always_ff @(posedge clk) begin
    if (rst || !f_past_valid) begin
      f_watch_armed <= 1'b0;
      f_watch_done  <= 1'b0;
      f_watch_tag   <= '0;
      f_watch_age   <= '0;
    end 
    else begin
      if (f_watch_armed && !f_watch_done) begin
        f_watch_age <= f_watch_age + 1'b1;
        if (burst_done != '0 && burst_done_tag == f_watch_tag)
          f_watch_done <= 1'b1;
      end
      if (!f_watch_armed && f_watch_en && arb_req_accept_out) begin
        f_watch_armed <= 1'b1;
        f_watch_tag   <= accept_tag;
        f_watch_age   <= '0;
      end
    end
  end

  always @(posedge clk) begin
    if (f_past_valid && !rst) begin
      if (f_watch_armed)
        assume(!f_watch_en);
      if (f_watch_armed && !f_watch_done)
        assert(f_watch_age <= LATENCY_W'(MAX_LATENCY));
    end
  end

`endif

`ifdef DEADLOCK

  logic [7:0] f_stall_count;
  always @(posedge clk) begin
    if (rst || !f_past_valid)
      f_stall_count <= '0;
    else if (burst_done == 2'b00)
      f_stall_count <= f_stall_count + 1'b1;
    else
      f_stall_count <= '0;    
  end

  always @(posedge clk)
    if (f_past_valid && !rst)
      cover(f_stall_count > 5);

  always @(posedge clk)
    if (f_past_valid && !rst)
      assert(f_stall_count < DEADLOCK_BOUND);
      
`endif

`ifdef ADMISSION_LATENCY

  localparam int MAX_ADMISSION_LATENCY = 10; 
  localparam int ADMIT_LATENCY_W = $clog2(MAX_ADMISSION_LATENCY + 1);

  (* keep *) logic [ADMIT_LATENCY_W-1:0] f_admit_age_req0;
  (* keep *) logic [ADMIT_LATENCY_W-1:0] f_admit_age_req1;

  always_ff @(posedge clk) begin
    if (rst || !f_past_valid) begin
      f_admit_age_req0 <= '0;
      f_admit_age_req1 <= '0;
    end else begin
      if (req_valid[0] && !req_accept[0]) begin
        f_admit_age_req0 <= f_admit_age_req0 + 1'b1;
      end else begin
        f_admit_age_req0 <= '0;
      end

      if (req_valid[1] && !req_accept[1]) begin
        f_admit_age_req1 <= f_admit_age_req1 + 1'b1;
      end else begin
        f_admit_age_req1 <= '0;
      end
    end
  end

  always @(posedge clk) begin
    if (f_past_valid && !rst) begin
      assert(f_admit_age_req0 <= ADMIT_LATENCY_W'(MAX_ADMISSION_LATENCY));
      assert(f_admit_age_req1 <= ADMIT_LATENCY_W'(MAX_ADMISSION_LATENCY));
    end
  end

`endif

`ifdef TOTAL_LATENCY

localparam int MAX_TOTAL_LATENCY = 21;
localparam int TOTAL_LATENCY_W   = $clog2(MAX_TOTAL_LATENCY + 1);

(* keep *) logic f_tot_watch_active;
(* keep *) logic f_tot_watch_accepted;
(* keep *) logic f_tot_watch_done;
(* keep *) logic [TAG_W-1:0] f_tot_watch_tag;
(* keep *) logic [TOTAL_LATENCY_W-1:0] f_tot_watch_age;

always_ff @(posedge clk) begin
    if (rst || !f_past_valid) begin

        f_tot_watch_active   <= 1'b0;
        f_tot_watch_accepted <= 1'b0;
        f_tot_watch_done     <= 1'b0;
        f_tot_watch_tag      <= '0;
        f_tot_watch_age      <= '0;

    end else begin

        if (f_tot_watch_active && !f_tot_watch_done)
            f_tot_watch_age <= f_tot_watch_age + 1'b1;

        if (f_tot_watch_active && !f_tot_watch_accepted && req_accept[0]) begin
            f_tot_watch_tag      <= accept_tag;
            f_tot_watch_accepted <= 1'b1;
        end

        if (f_tot_watch_active && f_tot_watch_accepted && 
            burst_done[0] && (burst_done_tag == f_tot_watch_tag)) begin

            f_tot_watch_done   <= 1'b1;
            f_tot_watch_active <= 1'b0;
        end

        if (!f_tot_watch_active && !f_tot_watch_done) begin

            if (f_watch_en && req_valid[0]) begin

                f_tot_watch_active <= 1'b1;
                f_tot_watch_age    <= '0;

                if (req_accept[0]) begin
                    f_tot_watch_tag      <= accept_tag;
                    f_tot_watch_accepted <= 1'b1;
                end else begin
                    f_tot_watch_accepted <= 1'b0;
                end
            end
        end

    end
end

always @(posedge clk) begin
    if (f_past_valid && !rst) begin

        if (f_tot_watch_active)
            assume(!f_watch_en);

        if (f_tot_watch_active && !f_tot_watch_done)
            assert(f_tot_watch_age <= TOTAL_LATENCY_W'(MAX_TOTAL_LATENCY));
    end
end

`endif

/*
  logic [7:0] f_stall_count;
  always @(posedge clk) begin
    if (rst || !f_past_valid)
      f_stall_count <= '0;
    else
      f_stall_count <= f_stall_count + 1'b1;  
  end

  always @(posedge clk)
    if (f_past_valid && !rst)
      cover(f_stall_count > 20);
*/

`endif

endmodule