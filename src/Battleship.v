/*
 * BATTLESHIP for VGA Playground (https://vga-playground.com)
 * You vs. the CPU, real rules.
 *
 *  1. PLACE SHIPS : place your 5 ships on the LEFT board (YOU).
 *                   Green preview = legal spot, red = blocked / off the board.
 *  2. The CPU hides its fleet at random on the RIGHT board (CPU).
 *  3. Take turns firing. You aim on the right board; the CPU fires at yours.
 *     First to sink all 17 ship squares wins.
 *
 * Controls (ui_in):
 *   [0] left   [1] right   [2] up   [3] down
 *   [4] place ship / FIRE
 *   [5] rotate ship (while placing)
 *   [6] new game
 *   [7] cheat: show CPU ships (hold)
 *
 * Fleet: carrier 5, battleship 4, cruiser 3, submarine 3, destroyer 2
 *
 * CPU AI: hunts on a checkerboard pattern; after a hit it shoots around
 * the hit, preferring to continue along a line of hits, until the ship sinks.
 */

`default_nettype none

module tt_um_vga_example(
  input  wire [7:0] ui_in,    // Dedicated inputs
  output wire [7:0] uo_out,   // Dedicated outputs
  input  wire [7:0] uio_in,   // IOs: Input path
  output wire [7:0] uio_out,  // IOs: Output path
  output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
  input  wire       ena,      // always 1 when the design is powered, so you can ignore it
  input  wire       clk,      // clock
  input  wire       rst_n     // reset_n - low to reset
);

  // ==========================================================
  // VGA plumbing (Tiny VGA pinout)
  // ==========================================================
  wire hsync, vsync, video_active;
  wire [9:0] pix_x, pix_y;
  reg  [1:0] R, G, B;

  assign uo_out  = {hsync, B[0], G[0], R[0], vsync, B[1], G[1], R[1]};
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;
  wire _unused_ok = &{ena, uio_in};

  hvsync_generator hvsync_gen(
    .clk(clk),
    .reset(~rst_n),
    .hsync(hsync),
    .vsync(vsync),
    .display_on(video_active),
    .hpos(pix_x),
    .vpos(pix_y)
  );

  // ==========================================================
  // Constants
  // ==========================================================
  localparam [2:0] S_PLACE     = 3'd0,  // player placing ships
                   S_CPU_SETUP = 3'd1,  // CPU placing ships at random
                   S_P_TURN    = 3'd2,  // player aiming
                   S_P_WAIT    = 3'd3,  // showing result of player's shot
                   S_C_THINK   = 3'd4,  // CPU choosing a target
                   S_C_WAIT    = 3'd5,  // showing result of CPU's shot
                   S_WIN       = 3'd6,
                   S_LOSE      = 3'd7;

  localparam [5:0] WAIT_FRAMES = 6'd50; // ~0.8 s pause after each shot

  // Character codes for the little text renderer
  localparam [4:0] CH_SP = 5'd0,  CH_A = 5'd1,  CH_C = 5'd2,  CH_E = 5'd3,
                   CH_H  = 5'd4,  CH_I = 5'd5,  CH_K = 5'd6,  CH_L = 5'd7,
                   CH_M  = 5'd8,  CH_N = 5'd9,  CH_O = 5'd10, CH_P = 5'd11,
                   CH_R  = 5'd12, CH_S = 5'd13, CH_T = 5'd14, CH_U = 5'd15,
                   CH_W  = 5'd16, CH_Y = 5'd17, CH_EX = 5'd18;

  // ==========================================================
  // Helper functions
  // ==========================================================

  // Ship lengths, ship id 1..5
  function [2:0] ship_len;
    input [2:0] id;
    begin
      case (id)
        3'd1:    ship_len = 3'd5;
        3'd2:    ship_len = 3'd4;
        3'd3:    ship_len = 3'd3;
        3'd4:    ship_len = 3'd3;
        3'd5:    ship_len = 3'd2;
        default: ship_len = 3'd0;
      endcase
    end
  endfunction

  // Does a ship of length len at (x,y) fit on the board without overlapping?
  // o = 0 horizontal, 1 vertical
  function fits;
    input [63:0] occ;
    input [2:0]  x;
    input [2:0]  y;
    input        o;
    input [2:0]  len;
    integer j;
    reg ok;
    reg [3:0] xx, yy;
    begin
      ok = 1'b1;
      for (j = 0; j < 5; j = j + 1) begin
        if (j < len) begin
          xx = {1'b0, x} + (o ? 4'd0 : j[3:0]);
          yy = {1'b0, y} + (o ? j[3:0] : 4'd0);
          if (xx[3] || yy[3])
            ok = 1'b0;
          else if (occ[{yy[2:0], xx[2:0]}])
            ok = 1'b0;
        end
      end
      fits = ok;
    end
  endfunction

  // Is board square (px,py) covered by a ship of length len at (x,y)?
  function covers;
    input [2:0] x;
    input [2:0] y;
    input       o;
    input [2:0] len;
    input [2:0] px;
    input [2:0] py;
    begin
      if (!o)
        covers = (py == y) && (px >= x) && ({1'b0, px} < {1'b0, x} + {1'b0, len});
      else
        covers = (px == x) && (py >= y) && ({1'b0, py} < {1'b0, y} + {1'b0, len});
    end
  endfunction

  // 5x7 font, 35 bits = 7 rows of 5 pixels, top row first
  function [34:0] glyph_bits;
    input [4:0] c;
    begin
      case (c)
        CH_A:  glyph_bits = 35'b01110_10001_10001_11111_10001_10001_10001;
        CH_C:  glyph_bits = 35'b01110_10001_10000_10000_10000_10001_01110;
        CH_E:  glyph_bits = 35'b11111_10000_10000_11110_10000_10000_11111;
        CH_H:  glyph_bits = 35'b10001_10001_10001_11111_10001_10001_10001;
        CH_I:  glyph_bits = 35'b01110_00100_00100_00100_00100_00100_01110;
        CH_K:  glyph_bits = 35'b10001_10010_10100_11000_10100_10010_10001;
        CH_L:  glyph_bits = 35'b10000_10000_10000_10000_10000_10000_11111;
        CH_M:  glyph_bits = 35'b10001_11011_10101_10101_10001_10001_10001;
        CH_N:  glyph_bits = 35'b10001_11001_10101_10011_10001_10001_10001;
        CH_O:  glyph_bits = 35'b01110_10001_10001_10001_10001_10001_01110;
        CH_P:  glyph_bits = 35'b11110_10001_10001_11110_10000_10000_10000;
        CH_R:  glyph_bits = 35'b11110_10001_10001_11110_10100_10010_10001;
        CH_S:  glyph_bits = 35'b01111_10000_10000_01110_00001_00001_11110;
        CH_T:  glyph_bits = 35'b11111_00100_00100_00100_00100_00100_00100;
        CH_U:  glyph_bits = 35'b10001_10001_10001_10001_10001_10001_01110;
        CH_W:  glyph_bits = 35'b10001_10001_10001_10101_10101_10101_01010;
        CH_Y:  glyph_bits = 35'b10001_10001_01010_00100_00100_00100_00100;
        CH_EX: glyph_bits = 35'b00100_00100_00100_00100_00100_00000_00100;
        default: glyph_bits = 35'b0;
      endcase
    end
  endfunction

  function [4:0] glyph_row;
    input [4:0] c;
    input [2:0] row;
    reg [34:0] g;
    begin
      g = glyph_bits(c);
      if (row == 3'd7)
        glyph_row = 5'b0;
      else
        glyph_row = g[34 - 5*row -: 5];
    end
  endfunction

  // Messages (right-aligned in the vector; read with msg_len)
  function [59:0] msg_bits;
    input [3:0] id;
    begin
      case (id)
        4'd0:  msg_bits = {CH_P,CH_L,CH_A,CH_C,CH_E,CH_SP,CH_S,CH_H,CH_I,CH_P,CH_S}; // PLACE SHIPS
        4'd1:  msg_bits = {CH_Y,CH_O,CH_U,CH_R,CH_SP,CH_T,CH_U,CH_R,CH_N};           // YOUR TURN
        4'd2:  msg_bits = {CH_M,CH_I,CH_S,CH_S};                                     // MISS
        4'd3:  msg_bits = {CH_H,CH_I,CH_T,CH_EX};                                    // HIT!
        4'd4:  msg_bits = {CH_S,CH_U,CH_N,CH_K,CH_EX};                               // SUNK!
        4'd5:  msg_bits = {CH_C,CH_P,CH_U,CH_SP,CH_M,CH_I,CH_S,CH_S};                // CPU MISS
        4'd6:  msg_bits = {CH_C,CH_P,CH_U,CH_SP,CH_H,CH_I,CH_T,CH_EX};               // CPU HIT!
        4'd7:  msg_bits = {CH_C,CH_P,CH_U,CH_SP,CH_S,CH_U,CH_N,CH_K,CH_EX};          // CPU SUNK!
        4'd8:  msg_bits = {CH_Y,CH_O,CH_U,CH_SP,CH_W,CH_I,CH_N,CH_EX};               // YOU WIN!
        4'd9:  msg_bits = {CH_Y,CH_O,CH_U,CH_SP,CH_L,CH_O,CH_S,CH_E};                // YOU LOSE
        4'd10: msg_bits = {CH_Y,CH_O,CH_U};                                          // YOU
        4'd11: msg_bits = {CH_C,CH_P,CH_U};                                          // CPU
        default: msg_bits = 60'b0;
      endcase
    end
  endfunction

  function [3:0] msg_len;
    input [3:0] id;
    begin
      case (id)
        4'd0:  msg_len = 4'd11;
        4'd1:  msg_len = 4'd9;
        4'd2:  msg_len = 4'd4;
        4'd3:  msg_len = 4'd4;
        4'd4:  msg_len = 4'd5;
        4'd5:  msg_len = 4'd8;
        4'd6:  msg_len = 4'd8;
        4'd7:  msg_len = 4'd9;
        4'd8:  msg_len = 4'd8;
        4'd9:  msg_len = 4'd8;
        4'd10: msg_len = 4'd3;
        4'd11: msg_len = 4'd3;
        default: msg_len = 4'd0;
      endcase
    end
  endfunction

  function [4:0] msg_char;
    input [3:0] id;
    input [3:0] pos;
    reg [59:0] s;
    reg [3:0]  len;
    integer    bi;
    begin
      s   = msg_bits(id);
      len = msg_len(id);
      if (pos >= len)
        msg_char = CH_SP;
      else begin
        bi = 5 * (len - 1 - pos);
        msg_char = s[bi +: 5];
      end
    end
  endfunction

  // Text pixel. Big = 4x scale (32 px per char), else 2x (16 px per char).
  function txt_on;
    input [3:0] id;
    input [9:0] tx;
    input [9:0] ty;
    input       is_big;
    reg [3:0] pos;
    reg [2:0] col, row;
    reg [4:0] g;
    begin
      if (is_big) begin
        pos = tx[8:5]; col = tx[4:2]; row = ty[4:2];
      end else begin
        pos = tx[7:4]; col = tx[3:1]; row = ty[3:1];
      end
      g = glyph_row(msg_char(id, pos), row);
      txt_on = (col >= 3'd1) && (col <= 3'd5) && g[3'd5 - col];
    end
  endfunction

  // Fleet status bar: which ship does 8-px unit u belong to?
  function [2:0] unit_ship;
    input [4:0] u;
    begin
      if      (u <= 5'd4)                 unit_ship = 3'd1;
      else if (u >= 5'd6  && u <= 5'd9)   unit_ship = 3'd2;
      else if (u >= 5'd11 && u <= 5'd13)  unit_ship = 3'd3;
      else if (u >= 5'd15 && u <= 5'd17)  unit_ship = 3'd4;
      else if (u >= 5'd19 && u <= 5'd20)  unit_ship = 3'd5;
      else                                unit_ship = 3'd0;
    end
  endfunction

  // ==========================================================
  // Inputs: sampled once per frame, rising-edge detect
  // ==========================================================
  wire       frame_tick = (pix_x == 10'd0) && (pix_y == 10'd0);
  wire [6:0] btn        = ui_in[6:0];
  wire       reveal     = ui_in[7];
  reg  [6:0] btn_prev;
  reg  [5:0] frame;
  wire [6:0] pressed    = btn & ~btn_prev;
  wire       new_game   = frame_tick && pressed[6];

  always @(posedge clk) begin
    if (!rst_n) begin
      btn_prev <= 7'd0;
      frame    <= 6'd0;
    end else if (frame_tick) begin
      btn_prev <= btn;
      frame    <= frame + 6'd1;
    end
  end

  // Free-running random generator (never cleared by "new game", so each
  // game's CPU fleet depends on how long you took to place yours)
  reg [15:0] lfsr;
  always @(posedge clk) begin
    if (!rst_n)
      lfsr <= 16'hACE1;
    else
      lfsr <= lfsr[0] ? ((lfsr >> 1) ^ 16'hB400) : (lfsr >> 1);
  end

  // ==========================================================
  // Game state
  // ==========================================================
  reg [2:0]  phase;
  reg [2:0]  cur_x, cur_y;
  reg        orient;             // 0 horizontal, 1 vertical
  reg [2:0]  p_sidx, c_sidx;     // next ship to place (1..5, 6 = done)
  reg [63:0] p_occ, c_occ;       // ship present
  reg [63:0] p_shot, c_shot;     // square fired at
  reg [2:0]  pid [0:63];         // ship id on each player square
  reg [2:0]  cid [0:63];         // ship id on each CPU square
  reg [2:0]  p_hits [0:7];       // hits taken by each player ship
  reg [2:0]  c_hits [0:7];       // hits taken by each CPU ship
  reg [4:0]  p_total, c_total;   // total hits taken by each fleet
  reg [1:0]  res;                // last shot: 0 miss, 1 hit, 2 sunk
  reg [5:0]  timer;

  // CPU targeting
  reg [5:0]  scan_i;
  reg        fb_valid;
  reg [5:0]  fb_idx;
  reg        hunt;

  integer k;
  reg [5:0] pi;

  wire [5:0] cur_idx = {cur_y, cur_x};

  wire [7:0] p_sunk = {2'b00, p_hits[5] == 3'd2, p_hits[4] == 3'd3, p_hits[3] == 3'd3,
                       p_hits[2] == 3'd4, p_hits[1] == 3'd5, 1'b0};
  wire [7:0] c_sunk = {2'b00, c_hits[5] == 3'd2, c_hits[4] == 3'd3, c_hits[3] == 3'd3,
                       c_hits[2] == 3'd4, c_hits[1] == 3'd5, 1'b0};

  // Player placement
  wire [2:0] p_len    = ship_len(p_sidx);
  wire       place_ok = fits(p_occ, cur_x, cur_y, orient, p_len);

  // CPU random placement candidate
  wire [2:0] rx = lfsr[2:0];
  wire [2:0] ry = lfsr[5:3];
  wire       ro = lfsr[6];
  wire [2:0] c_len   = ship_len(c_sidx);
  wire       c_fits  = fits(c_occ, rx, ry, ro, c_len);

  // ----------------------------------------------------------
  // CPU AI: scan one square per clock looking for hits on
  // ships that are not sunk yet, and pick a neighbour to shoot.
  // ----------------------------------------------------------
  wire [63:0] p_hu;   // hit square of a ship that is still afloat
  genvar gi;
  generate
    for (gi = 0; gi < 64; gi = gi + 1) begin : g_hu
      assign p_hu[gi] = p_shot[gi] & p_occ[gi] & ~p_sunk[pid[gi]];
    end
  endgenerate

  wire [2:0] sx = scan_i[2:0];
  wire [2:0] sy = scan_i[5:3];
  wire up_ok = (sy != 3'd0);
  wire dn_ok = (sy != 3'd7);
  wire lf_ok = (sx != 3'd0);
  wire rt_ok = (sx != 3'd7);
  wire [5:0] i_up = scan_i - 6'd8;
  wire [5:0] i_dn = scan_i + 6'd8;
  wire [5:0] i_lf = scan_i - 6'd1;
  wire [5:0] i_rt = scan_i + 6'd1;

  wire here  = p_hu[scan_i];
  wire c_up  = here && up_ok && !p_shot[i_up];
  wire c_dn  = here && dn_ok && !p_shot[i_dn];
  wire c_lf  = here && lf_ok && !p_shot[i_lf];
  wire c_rt  = here && rt_ok && !p_shot[i_rt];
  // "line" candidates: continue a line of two hits
  wire l_up  = c_up && dn_ok && p_hu[i_dn];
  wire l_dn  = c_dn && up_ok && p_hu[i_up];
  wire l_lf  = c_lf && rt_ok && p_hu[i_rt];
  wire l_rt  = c_rt && lf_ok && p_hu[i_lf];

  wire       scan_line = l_up | l_dn | l_lf | l_rt;
  wire [5:0] line_idx  = l_up ? i_up : l_dn ? i_dn : l_lf ? i_lf : i_rt;
  wire       scan_any  = c_up | c_dn | c_lf | c_rt;
  wire [5:0] any_idx   = c_up ? i_up : c_dn ? i_dn : c_lf ? i_lf : i_rt;

  wire [5:0] rnd = lfsr[5:0];

  reg       cpu_fire;
  reg [5:0] cpu_tgt;
  always @(*) begin
    cpu_fire = 1'b0;
    cpu_tgt  = 6'd0;
    if (phase == S_C_THINK) begin
      if (!hunt) begin
        if (scan_line) begin
          cpu_fire = 1'b1; cpu_tgt = line_idx;
        end else if (scan_i == 6'd63) begin
          if (fb_valid) begin
            cpu_fire = 1'b1; cpu_tgt = fb_idx;
          end else if (scan_any) begin
            cpu_fire = 1'b1; cpu_tgt = any_idx;
          end
        end
      end else if (!p_shot[rnd] && (rnd[0] == rnd[3])) begin
        // hunt mode: random square on a checkerboard
        cpu_fire = 1'b1; cpu_tgt = rnd;
      end
    end
  end

  // ==========================================================
  // Main game logic
  // ==========================================================
  always @(posedge clk) begin
    if (!rst_n || new_game) begin
      phase    <= S_PLACE;
      cur_x    <= 3'd0;
      cur_y    <= 3'd0;
      orient   <= 1'b0;
      p_sidx   <= 3'd1;
      c_sidx   <= 3'd1;
      p_occ    <= 64'd0;
      c_occ    <= 64'd0;
      p_shot   <= 64'd0;
      c_shot   <= 64'd0;
      p_total  <= 5'd0;
      c_total  <= 5'd0;
      res      <= 2'd0;
      timer    <= 6'd0;
      scan_i   <= 6'd0;
      fb_valid <= 1'b0;
      fb_idx   <= 6'd0;
      hunt     <= 1'b0;
      for (k = 0; k < 64; k = k + 1) begin
        pid[k] <= 3'd0;
        cid[k] <= 3'd0;
      end
      for (k = 0; k < 8; k = k + 1) begin
        p_hits[k] <= 3'd0;
        c_hits[k] <= 3'd0;
      end
    end else begin
      if (frame_tick && timer != 6'd0)
        timer <= timer - 6'd1;

      case (phase)

        // ---------------- you place your fleet ----------------
        S_PLACE: if (frame_tick) begin
          if (pressed[0]) cur_x <= cur_x - 3'd1;
          if (pressed[1]) cur_x <= cur_x + 3'd1;
          if (pressed[2]) cur_y <= cur_y - 3'd1;
          if (pressed[3]) cur_y <= cur_y + 3'd1;
          if (pressed[5]) orient <= ~orient;
          if (pressed[4] && place_ok) begin
            for (k = 0; k < 5; k = k + 1) begin
              if (k < p_len) begin
                pi = orient ? {cur_y + k[2:0], cur_x} : {cur_y, cur_x + k[2:0]};
                p_occ[pi] <= 1'b1;
                pid[pi]   <= p_sidx;
              end
            end
            p_sidx <= p_sidx + 3'd1;
            if (p_sidx == 3'd5) begin
              phase <= S_CPU_SETUP;
              cur_x <= 3'd0;
              cur_y <= 3'd0;
            end
          end
        end

        // ---------------- CPU hides its fleet (one try per clock) ----------------
        S_CPU_SETUP: begin
          if (c_sidx == 3'd6) begin
            phase <= S_P_TURN;
          end else if (c_fits) begin
            for (k = 0; k < 5; k = k + 1) begin
              if (k < c_len) begin
                pi = ro ? {ry + k[2:0], rx} : {ry, rx + k[2:0]};
                c_occ[pi] <= 1'b1;
                cid[pi]   <= c_sidx;
              end
            end
            c_sidx <= c_sidx + 3'd1;
          end
        end

        // ---------------- your shot ----------------
        S_P_TURN: if (frame_tick) begin
          if (pressed[0]) cur_x <= cur_x - 3'd1;
          if (pressed[1]) cur_x <= cur_x + 3'd1;
          if (pressed[2]) cur_y <= cur_y - 3'd1;
          if (pressed[3]) cur_y <= cur_y + 3'd1;
          if (pressed[4] && !c_shot[cur_idx]) begin
            c_shot[cur_idx] <= 1'b1;
            if (c_occ[cur_idx]) begin
              c_hits[cid[cur_idx]] <= c_hits[cid[cur_idx]] + 3'd1;
              c_total <= c_total + 5'd1;
              res <= (c_hits[cid[cur_idx]] + 3'd1 == ship_len(cid[cur_idx])) ? 2'd2 : 2'd1;
              if (c_total == 5'd16)
                phase <= S_WIN;
              else begin
                phase <= S_P_WAIT;
                timer <= WAIT_FRAMES;
              end
            end else begin
              res   <= 2'd0;
              phase <= S_P_WAIT;
              timer <= WAIT_FRAMES;
            end
          end
        end

        S_P_WAIT: if (frame_tick && timer == 6'd0) begin
          phase    <= S_C_THINK;
          scan_i   <= 6'd0;
          fb_valid <= 1'b0;
          hunt     <= 1'b0;
        end

        // ---------------- CPU's shot ----------------
        S_C_THINK: begin
          if (cpu_fire) begin
            p_shot[cpu_tgt] <= 1'b1;
            if (p_occ[cpu_tgt]) begin
              p_hits[pid[cpu_tgt]] <= p_hits[pid[cpu_tgt]] + 3'd1;
              p_total <= p_total + 5'd1;
              res <= (p_hits[pid[cpu_tgt]] + 3'd1 == ship_len(pid[cpu_tgt])) ? 2'd2 : 2'd1;
              if (p_total == 5'd16)
                phase <= S_LOSE;
              else begin
                phase <= S_C_WAIT;
                timer <= WAIT_FRAMES;
              end
            end else begin
              res   <= 2'd0;
              phase <= S_C_WAIT;
              timer <= WAIT_FRAMES;
            end
          end else if (!hunt) begin
            if (scan_any && !fb_valid) begin
              fb_valid <= 1'b1;
              fb_idx   <= any_idx;
            end
            if (scan_i == 6'd63) hunt <= 1'b1;
            scan_i <= scan_i + 6'd1;
          end
        end

        S_C_WAIT: if (frame_tick && timer == 6'd0) begin
          phase <= S_P_TURN;
        end

        default: ; // S_WIN / S_LOSE: wait for new game

      endcase
    end
  end

  // ==========================================================
  // Screen layout (640x480)
  //   message      y 20..51   (4x text, centred)
  //   labels       y 70..85   (YOU / CPU)
  //   boards       y 96..352  left x 48..304, right x 336..592, 32 px squares
  //   fleet bars   y 364..371
  // ==========================================================

  // ---------- text ----------
  reg [3:0] msg_id;
  always @(*) begin
    case (phase)
      S_PLACE, S_CPU_SETUP: msg_id = 4'd0;
      S_P_TURN, S_C_THINK:  msg_id = 4'd1;
      S_P_WAIT:             msg_id = 4'd2 + {2'b00, res};
      S_C_WAIT:             msg_id = 4'd5 + {2'b00, res};
      S_WIN:                msg_id = 4'd8;
      default:              msg_id = 4'd9;
    endcase
  end

  wire [3:0] m_len  = msg_len(msg_id);
  wire [9:0] m_x0   = 10'd320 - {2'b00, m_len, 4'b0000};
  wire [9:0] m_tx   = pix_x - m_x0;
  wire [9:0] m_ty   = pix_y - 10'd20;
  wire       in_msg = (pix_y >= 10'd20) && (pix_y < 10'd52) &&
                      (pix_x >= m_x0) && (m_tx < {1'b0, m_len, 5'b00000});
  wire       msg_px = in_msg && txt_on(msg_id, m_tx, m_ty, 1'b1);

  wire [9:0] l_ty    = pix_y - 10'd70;
  wire       in_lrow = (pix_y >= 10'd70) && (pix_y < 10'd86);
  wire       you_px  = in_lrow && (pix_x >= 10'd152) && (pix_x < 10'd200) &&
                       txt_on(4'd10, pix_x - 10'd152, l_ty, 1'b0);
  wire       cpu_px  = in_lrow && (pix_x >= 10'd440) && (pix_x < 10'd488) &&
                       txt_on(4'd11, pix_x - 10'd440, l_ty, 1'b0);

  // ---------- boards ----------
  wire in_by = (pix_y >= 10'd96) && (pix_y <= 10'd352);
  wire in_lb = in_by && (pix_x >= 10'd48)  && (pix_x <= 10'd304);
  wire in_rb = in_by && (pix_x >= 10'd336) && (pix_x <= 10'd592);

  wire [9:0] bx = in_rb ? (pix_x - 10'd336) : (pix_x - 10'd48);
  wire [9:0] by = pix_y - 10'd96;
  wire [2:0] cx = bx[7:5];
  wire [2:0] cy = by[7:5];
  wire [4:0] lx = bx[4:0];
  wire [4:0] ly = by[4:0];
  wire [5:0] cidx = {cy, cx};

  wire gline = (lx == 5'd0) || (ly == 5'd0);
  wire inset = (lx >= 5'd4) && (lx <= 5'd28) && (ly >= 5'd4) && (ly <= 5'd28);
  wire edge3 = (lx <= 5'd3) || (lx >= 5'd29) || (ly <= 5'd3) || (ly >= 5'd29);

  wire [4:0] dx = (lx >= 5'd16) ? (lx - 5'd16) : (5'd16 - lx);
  wire [4:0] dy = (ly >= 5'd16) ? (ly - 5'd16) : (5'd16 - ly);
  wire [5:0] dsum = {1'b0, dx} + {1'b0, dy};
  wire miss_dot = (dsum < 6'd5);
  wire xmark    = (dx < 5'd9) && ((dx == dy) || (dx == dy + 5'd1) || (dy == dx + 5'd1));

  wire own_ship = p_occ[cidx];
  wire own_shot = p_shot[cidx];
  wire own_sunk = p_sunk[pid[cidx]];
  wire preview  = (phase == S_PLACE) && covers(cur_x, cur_y, orient, p_len, cx, cy);

  wire en_ship  = c_occ[cidx];
  wire en_shot  = c_shot[cidx];
  wire en_sunk  = c_sunk[cid[cidx]];
  wire aim      = (phase == S_P_TURN) && (cx == cur_x) && (cy == cur_y) && edge3;
  wire show_en  = reveal || (phase == S_LOSE);
  wire setup    = (phase == S_PLACE) || (phase == S_CPU_SETUP);

  // ---------- fleet status bars ----------
  wire in_fy   = (pix_y >= 10'd364) && (pix_y < 10'd372);
  wire in_lf   = in_fy && (pix_x >= 10'd92)  && (pix_x < 10'd260);
  wire in_rf   = in_fy && (pix_x >= 10'd380) && (pix_x < 10'd548);
  wire [9:0] fx = in_rf ? (pix_x - 10'd380) : (pix_x - 10'd92);
  wire [2:0] fsid = (fx[2:0] == 3'd7) ? 3'd0 : unit_ship(fx[7:3]);

  // ==========================================================
  // Colours (2 bits per channel)
  // ==========================================================
  always @(*) begin
    {R, G, B} = 6'b000000;
    if (video_active) begin
      // background
      if (phase == S_WIN && frame[4])
        {R, G, B} = {2'd0, 2'd1, 2'd0};
      else if (phase == S_LOSE && frame[4])
        {R, G, B} = {2'd1, 2'd0, 2'd0};
      else
        {R, G, B} = {2'd0, 2'd0, 2'd1};

      if (msg_px) begin
        if (phase == S_WIN)       {R, G, B} = {2'd0, 2'd3, 2'd0};
        else if (phase == S_LOSE) {R, G, B} = {2'd3, 2'd1, 2'd1};
        else                      {R, G, B} = {2'd3, 2'd3, 2'd0};
      end else if (you_px) begin
        {R, G, B} = setup ? {2'd3, 2'd3, 2'd0} : {2'd3, 2'd3, 2'd3};
      end else if (cpu_px) begin
        {R, G, B} = (phase == S_P_TURN) ? {2'd3, 2'd3, 2'd0} : {2'd3, 2'd3, 2'd3};

      // ----- your board -----
      end else if (in_lb) begin
        if (gline)
          {R, G, B} = {2'd1, 2'd2, 2'd3};
        else if (preview)
          {R, G, B} = place_ok ? {2'd0, 2'd3, 2'd0} : {2'd3, 2'd0, 2'd1};
        else if (own_shot && own_ship) begin
          if (own_sunk) {R, G, B} = xmark ? {2'd3, 2'd0, 2'd0} : {2'd1, 2'd0, 2'd0};
          else          {R, G, B} = xmark ? {2'd3, 2'd3, 2'd0} : {2'd3, 2'd0, 2'd0};
        end else if (own_shot)
          {R, G, B} = miss_dot ? {2'd3, 2'd3, 2'd3} : {2'd0, 2'd1, 2'd2};
        else if (own_ship && inset)
          {R, G, B} = {2'd2, 2'd2, 2'd2};
        else
          {R, G, B} = {2'd0, 2'd1, 2'd2};

      // ----- enemy board -----
      end else if (in_rb) begin
        if (gline)
          {R, G, B} = {2'd1, 2'd2, 2'd3};
        else if (aim)
          {R, G, B} = {2'd3, 2'd3, 2'd0};
        else if (en_shot && en_ship) begin
          if (en_sunk) {R, G, B} = xmark ? {2'd3, 2'd0, 2'd0} : {2'd1, 2'd0, 2'd0};
          else         {R, G, B} = xmark ? {2'd3, 2'd3, 2'd0} : {2'd3, 2'd0, 2'd0};
        end else if (en_shot)
          {R, G, B} = miss_dot ? {2'd3, 2'd3, 2'd3} : {2'd0, 2'd1, 2'd2};
        else if (en_ship && show_en && inset)
          {R, G, B} = {2'd1, 2'd1, 2'd1};
        else
          {R, G, B} = setup ? {2'd0, 2'd0, 2'd2} : {2'd0, 2'd1, 2'd2};

      // ----- fleet status -----
      end else if (in_lf && fsid != 3'd0) begin
        if (p_sunk[fsid])       {R, G, B} = {2'd2, 2'd0, 2'd0};
        else if (fsid < p_sidx) {R, G, B} = {2'd2, 2'd2, 2'd2};
        else                    {R, G, B} = {2'd1, 2'd1, 2'd1};
      end else if (in_rf && fsid != 3'd0) begin
        if (c_sunk[fsid])       {R, G, B} = {2'd2, 2'd0, 2'd0};
        else                    {R, G, B} = {2'd0, 2'd2, 2'd3};
      end
    end
  end

endmodule