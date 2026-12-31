`default_nettype none


module riscv #(
    parameter AXI_MMIO = 1'b0
)(
      clk,
      reset,
      uart_en,
      uart_tx_data,
      trap,
      trap_cause,
      mmio_valid,
      mmio_write,
      mmio_addr,
      mmio_wdata,
      mmio_wstrb,
      mmio_ready,
      mmio_error,
      mmio_rdata,
      ram_en,
      ram_addr,
      ram_wdata,
      ram_wstrb,
      ram_read
    );

    // AXI UART Liteのアドレス範囲は0x40600000～0x4060ffff。
    localparam [31:0] UART_MMIO_BASE = 32'h4060_0000;
    localparam [31:0] UART_TX_ADDR = UART_MMIO_BASE + 32'h4;
    localparam [31:0] MMIO_MASK = 32'hffff0000;

    input wire clk;             // clock
    input wire reset;           // reset
    output reg uart_en;
    output reg [7:0] uart_tx_data;
    // Sticky fault indication; reset is the only way to resume (no privileged ISA).
    output reg trap;
    output reg [3:0] trap_cause;
    // AXI自体は外部ラッパーで処理します。応答まで現在の命令を保持します。
    output wire mmio_valid, mmio_write;
    output wire [31:0] mmio_addr, mmio_wdata;
    output wire [3:0] mmio_wstrb;
    input wire mmio_ready, mmio_error;
    input wire [31:0] mmio_rdata;
    output wire ram_en;
    output wire [7:0] ram_addr;
    output wire [31:0] ram_wdata;
    output wire [3:0] ram_wstrb;
    input wire [31:0] ram_read;

    typedef enum logic [2:0] {
        FETCH, DECODE, EXECUTE, MEMORY, WRITEBACK
    } state_t;
    state_t state;

    // One synchronous RAM port is shared by instruction fetch and data access.
    localparam addr_width = 8;
    reg [31:0] pc;
    reg [31:0] instruction, a, b;
    reg [31:0] jump_addr;
    reg is_jump;
    wire [31:0] pc_plus = pc + 4;
    wire [31:0] next_pc = is_jump ? jump_addr : pc_plus;
    wire fetch_valid = (pc[31:addr_width+2] == 0) && (pc[1:0] == 0);
    wire [31:0] inst = (state == DECODE) ? ram_read : instruction;
    wire active = !reset && !trap;

    // decode
    wire [6:0] opcode = inst[6:0];
    wire [2:0] funct3  = inst[14:12];
    wire [6:0] funct7  = inst[31:25];
    wire [4:0] rd     = inst[11:7];
    wire [4:0] rs1     = inst[19:15];
    wire [4:0] rs2     = inst[24:20];
    wire [4:0] shamt  = inst[24:20];
    wire sign   = inst[31];
    wire [11:0] imm    = inst[31:20];

    wire   [31:0] broffset  = {{19{sign}},inst[31],inst[7],inst[30:25],inst[11:8],1'b0};
    wire   [31:0] simm      = {{20{sign}},inst[31:20]};
    wire   [31:0] stimm     = {{20{sign}},inst[31:25],inst[11:7]};
    wire   [31:0] uimm      = {inst[31:12],12'h0};
    wire   [31:0] jaloffset = {{11{sign}},inst[31],inst[19:12],inst[20],inst[30:21],1'b0};

    wire i_auipc = (opcode == 7'b0010111);
    wire i_lui   = (opcode == 7'b0110111);
    wire i_jal   = (opcode == 7'b1101111);
    wire i_jalr  = (opcode == 7'b1100111) & (funct3 == 3'b000);
    wire i_beq   = (opcode == 7'b1100011) & (funct3 == 3'b000);
    wire i_bne   = (opcode == 7'b1100011) & (funct3 == 3'b001);
    wire i_blt   = (opcode == 7'b1100011) & (funct3 == 3'b100);
    wire i_bge   = (opcode == 7'b1100011) & (funct3 == 3'b101);
    wire i_bltu  = (opcode == 7'b1100011) & (funct3 == 3'b110);
    wire i_bgeu  = (opcode == 7'b1100011) & (funct3 == 3'b111);
    wire i_lb    = (opcode == 7'b0000011) & (funct3 == 3'b000);
    wire i_lh    = (opcode == 7'b0000011) & (funct3 == 3'b001);
    wire i_lw    = (opcode == 7'b0000011) & (funct3 == 3'b010);
    wire i_lbu   = (opcode == 7'b0000011) & (funct3 == 3'b100);
    wire i_lhu   = (opcode == 7'b0000011) & (funct3 == 3'b101);
    wire i_sb    = (opcode == 7'b0100011) & (funct3 == 3'b000);
    wire i_sh    = (opcode == 7'b0100011) & (funct3 == 3'b001);
    wire i_sw    = (opcode == 7'b0100011) & (funct3 == 3'b010);
    wire i_addi  = (opcode == 7'b0010011) & (funct3 == 3'b000);
    wire i_slti  = (opcode == 7'b0010011) & (funct3 == 3'b010);
    wire i_sltiu = (opcode == 7'b0010011) & (funct3 == 3'b011);
    wire i_xori  = (opcode == 7'b0010011) & (funct3 == 3'b100);
    wire i_ori   = (opcode == 7'b0010011) & (funct3 == 3'b110);
    wire i_andi  = (opcode == 7'b0010011) & (funct3 == 3'b111);
    wire i_slli  = (opcode == 7'b0010011) & (funct3 == 3'b001) & (funct7 == 7'b0000000);
    wire i_srli  = (opcode == 7'b0010011) & (funct3 == 3'b101) & (funct7 == 7'b0000000);
    wire i_srai  = (opcode == 7'b0010011) & (funct3 == 3'b101) & (funct7 == 7'b0100000);
    wire i_add   = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0000000);
    wire i_sub   = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0100000);
    wire i_sll   = (opcode == 7'b0110011) & (funct3 == 3'b001) & (funct7 == 7'b0000000);
    wire i_slt   = (opcode == 7'b0110011) & (funct3 == 3'b010) & (funct7 == 7'b0000000);
    wire i_sltu  = (opcode == 7'b0110011) & (funct3 == 3'b011) & (funct7 == 7'b0000000);
    wire i_xor   = (opcode == 7'b0110011) & (funct3 == 3'b100) & (funct7 == 7'b0000000);
    wire i_srl   = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0000000);
    wire i_sra   = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0100000);
    wire i_or    = (opcode == 7'b0110011) & (funct3 == 3'b110) & (funct7 == 7'b0000000);
    wire i_and   = (opcode == 7'b0110011) & (funct3 == 3'b111) & (funct7 == 7'b0000000);

    wire i_fence  = (opcode == 7'b0001111) & (rd == 5'b00000) & (funct3 == 3'b000) & (rs1 == 5'b00000) & (inst[31:28] == 4'b0000);
    wire i_fencei = (opcode == 7'b0001111) & (rd == 5'b00000) & (funct3 == 3'b001) & (rs1 == 5'b00000) & (imm == 12'b000000000000);
    wire i_ecall  = (opcode == 7'b1110011) & (rd == 5'b00000) & (funct3 == 3'b000) & (rs1 == 5'b00000) & (imm == 12'b000000000000);
    wire i_ebreak = (opcode == 7'b1110011) & (rd == 5'b00000) & (funct3 == 3'b000) & (rs1 == 5'b00000) & (imm == 12'b000000000001);

    // rv32 zicsr
    wire i_csrrw  = (opcode == 7'b1110011) & (funct3 == 3'b001);
    wire i_csrrs  = (opcode == 7'b1110011) & (funct3 == 3'b010);
    wire i_csrrc  = (opcode == 7'b1110011) & (funct3 == 3'b011);
    wire i_csrrwi = (opcode == 7'b1110011) & (funct3 == 3'b101);
    wire i_csrrsi = (opcode == 7'b1110011) & (funct3 == 3'b110);
    wire i_csrrci = (opcode == 7'b1110011) & (funct3 == 3'b111);

    // rv32m
    wire i_mul    = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0000001);
    wire i_mulh   = (opcode == 7'b0110011) & (funct3 == 3'b001) & (funct7 == 7'b0000001);
    wire i_mulhsu = (opcode == 7'b0110011) & (funct3 == 3'b010) & (funct7 == 7'b0000001);
    wire i_mulhu  = (opcode == 7'b0110011) & (funct3 == 3'b011) & (funct7 == 7'b0000001);
    wire i_div    = (opcode == 7'b0110011) & (funct3 == 3'b100) & (funct7 == 7'b0000001);
    wire i_divu   = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0000001);
    wire i_rem    = (opcode == 7'b0110011) & (funct3 == 3'b110) & (funct7 == 7'b0000001);
    wire i_remu   = (opcode == 7'b0110011) & (funct3 == 3'b111) & (funct7 == 7'b0000001);

    reg    [31:0] regfile [1:31];                  //  regfile[0] is zero register.

    wire div_instruction = i_div || i_divu || i_rem || i_remu;
    wire div_busy, div_done;
    wire [31:0] div_quotient, div_remainder;
    wire div_wait = div_instruction && !div_done;

    mdiv divider (
        .clk(clk),
        .reset(reset),
        .start(active && state == EXECUTE && div_wait && !div_busy),
        .signed_op(i_div || i_rem),
        .dividend(a),
        .divisor(b),
        .busy(div_busy),
        .done(div_done),
        .quotient(div_quotient),
        .remainder(div_remainder)
    );

    // execute
    reg [31:0] store_data;
    reg [3:0] wmem;
    reg [4:0] rmem;

    reg [63:0] mul;
    reg is_load;
    reg is_store;
    reg is_write_back;
    reg [31:0] alu_out;

    reg fault;
    reg [3:0] fault_cause;
    reg legacy_uart;
    reg [31:0] saved_next_pc, result, saved_store_data, mmio_read_word;
    reg [3:0] saved_wmem;
    reg [4:0] saved_rmem;
    reg saved_write_back, saved_mmio, saved_uart;

    wire memory_active = active && state == MEMORY;
    wire mmio_wait = mmio_valid && !mmio_ready;
    assign mmio_valid = memory_active && saved_mmio;
    assign mmio_write = |saved_wmem;
    assign mmio_addr = {result[31:2], 2'b00};
    assign mmio_wdata = saved_store_data;
    assign mmio_wstrb = saved_wmem;

    always_comb begin
        legacy_uart = 0;
        alu_out = 0;
        is_write_back = 0;
        wmem = 0;
        rmem = 0;
        store_data = b;
        jump_addr = 0;
        mul = 0;
        is_load = 0;
        is_store = 0;
        is_jump = 0;
        fault = 0;
        fault_cause = 0;

        case (1'b1)
            i_add: begin
              alu_out = a + b;
              is_write_back = 1;
            end

            i_sub: begin
              alu_out = a - b;
              is_write_back = 1;
            end

            i_and: begin
              alu_out = a & b;
              is_write_back = 1;
            end

            i_or: begin
              alu_out = a | b;
              is_write_back = 1;
            end

            i_xor: begin
              alu_out = a ^ b;
              is_write_back = 1;
            end

            i_sll: begin
              alu_out = a << b[4:0];
              is_write_back = 1;
            end

            i_srl: begin
              alu_out = a >> b[4:0];
              is_write_back = 1;
            end

            i_sra: begin
              alu_out = $signed(a) >>> b[4:0];
              is_write_back = 1;
            end

            i_slli: begin
              alu_out = a << shamt;
              is_write_back = 1;
            end

            i_srli: begin
              alu_out = a >> shamt;
              is_write_back = 1;
            end

            i_srai: begin
              alu_out = $signed(a) >>> shamt;
              is_write_back = 1;
            end

            i_slt: begin
              if ($signed(a) < $signed(b)) alu_out = 1;
              is_write_back = 1;
            end

            i_sltu: begin
              if ({1'b0,a} < {1'b0,b}) alu_out = 1;
              is_write_back = 1;
            end

            i_addi: begin
              alu_out = a + simm;
              is_write_back = 1;
            end

            i_andi: begin
              alu_out = a & simm;
              is_write_back = 1;
            end

            i_ori: begin
              alu_out = a | simm;
              is_write_back = 1;
            end

            i_xori: begin                                  // xori
              alu_out = a ^ simm;
              is_write_back = 1;
            end

            i_slti: begin                                  // slti
              if ($signed(a) < $signed(simm)) alu_out = 1;
              is_write_back = 1;
            end

            i_sltiu: begin                                 // sltiu
              if (a < simm) alu_out = 1;
              is_write_back = 1;
            end

            i_lw: begin                                    // load 4bytes
              alu_out = a + simm;
              rmem = 5'b01111;
              is_write_back = 1;
              is_load = 1;
            end

            i_lbu: begin                                   // load 1byte unsigned
              alu_out = a + simm;
              rmem = 5'b00001 << alu_out[1:0];
              is_write_back = 1;
              is_load = 1;
            end

            i_lb: begin                                     // load 1byte
              alu_out = a + simm;
              rmem = (5'b00001 << alu_out[1:0]) | 5'b10000;
              is_write_back = 1;
              is_load = 1;
            end

            i_lhu: begin                                    // load 2bytes unsigned
              alu_out = a + simm;
              rmem = 5'b00011 << {alu_out[1],1'b0};
              is_write_back = 1;
              is_load = 1;
            end

            i_lh: begin                                     // load 2bytes
              alu_out = a + simm;
              rmem = (5'b00011 << {alu_out[1],1'b0}) | 5'b10000;
              is_write_back = 1;
              is_load = 1;
            end

            i_sb: begin                                    // 1 byte store
              alu_out = a + stimm;
              wmem    = 4'b0001 << alu_out[1:0];         // Which Byte position is it stored to?
              is_store = 1;

              case(wmem)
                4'b0001: store_data = {24'b0, b[7:0]};
                4'b0010: store_data = {16'b0, b[7:0], 8'b0};
                4'b0100: store_data = {8'b0, b[7:0], 16'b0};
                4'b1000: store_data = {b[7:0], 24'b0};
                default: store_data = 0;
              endcase

              if(!AXI_MMIO && alu_out == UART_TX_ADDR) begin
                   is_store = 0; // MMIO must not write the RAM array.
                   legacy_uart = 1;
              end
            end

            i_sh: begin                                    // 2 bytes store
              alu_out = a + stimm;
              wmem = 4'b0011 << {alu_out[1], 1'b0};        // Which Byte position is it sorted to?
              is_store = 1;

              case(wmem)
                4'b0011: store_data = {16'b0, b[15:0]};
                4'b1100: store_data = {b[15:0],16'b0};
                default: store_data = 0;
              endcase

            end

            i_sw: begin                                    // 4 bytes store
              alu_out = a + stimm;
              wmem = 4'b1111;                              // Which Byte position is it sorted to?
              is_store = 1;

            end

            i_beq: begin                                   // beq
              if (a == b) begin
                alu_out = 1;
                is_jump = 1;
                jump_addr = pc + broffset;
              end
            end

            i_bne: begin                                   // bne
              if (a != b)begin
               alu_out = 1;
               is_jump = 1;
               jump_addr = pc + broffset;
              end
            end

            i_blt: begin                                   // blt
              if ($signed(a) < $signed(b))begin
                alu_out = 1;
                is_jump = 1;
                jump_addr = pc + broffset;
              end
            end

            i_bge: begin                                   // bge
              if ($signed(a) >= $signed(b))begin
                alu_out = 1;
                is_jump = 1;
                jump_addr = pc + broffset;
              end
            end

            i_bltu: begin                                  // bltu
              if ({1'b0,a} < {1'b0,b})begin
                alu_out = 1;
                is_jump = 1;
                jump_addr = pc + broffset;
              end

            end

            i_bgeu: begin                                  // bgeu
              if ({1'b0,a} >= {1'b0,b})begin
                alu_out = 1;
                is_jump = 1;
                jump_addr = pc + broffset;
               end

            end

            i_auipc: begin                                 // auipc
              alu_out = pc + uimm;
              is_write_back = 1;
            end

            i_lui: begin                                   // lui
              alu_out = uimm;
              is_write_back = 1;
            end

            i_jal: begin
              alu_out = pc_plus;                       // set pc+4 to link register
              is_write_back = 1;
              jump_addr = pc + jaloffset;
              is_jump = 1;
            end

            i_jalr: begin
              alu_out = pc_plus;                       // set pc+4 to link register
              is_write_back = 1;
              jump_addr = (a + simm) & 32'hfffffffe;
              is_jump = 1;
            end

            i_mul: begin
                mul = $signed(a) * $signed(b);
                alu_out = mul[31:0];
                is_write_back = 1;
            end

            i_mulh:begin
                mul = $signed({{32{a[31]}}, a}) * $signed({{32{b[31]}}, b});
                alu_out = mul[63:32];
                is_write_back = 1;

            end

            i_mulhsu:begin
                mul = $signed({{32{a[31]}}, a}) * $signed({32'b0, b});
                alu_out = mul[63:32];
                is_write_back = 1;
            end

            i_mulhu:begin
                mul = a * b;
                alu_out = mul[63:32];
                is_write_back = 1;
            end

            i_div, i_divu, i_rem, i_remu: begin
                alu_out = (i_rem || i_remu) ? div_remainder : div_quotient;
                is_write_back = div_done;
            end
            // Memory is synchronous for writes and has no cache or outstanding accesses.
            i_fence, i_fencei: begin end
            i_ecall: begin fault = 1; fault_cause = 11; end
            i_ebreak: begin fault = 1; fault_cause = 3; end
            // Includes CSR instructions: Zicsr is not implemented by this core.
            default: begin fault = 1; fault_cause = 2; end
        endcase

        // Reject misaligned accesses instead of silently rounding the address down.
        if ((is_load || is_store) &&
            (((i_lh || i_lhu || i_sh) && alu_out[0]) ||
             ((i_lw || i_sw) && (alu_out[1:0] != 0)))) begin
            fault = 1;
            fault_cause = is_store ? 6 : 4;
        end else if ((is_load || is_store) && (alu_out[31:addr_width+2] != 0) &&
                     !(AXI_MMIO && ((alu_out & MMIO_MASK) == UART_MMIO_BASE))) begin
            fault = 1;
            fault_cause = is_store ? 7 : 5;
        end
        if (is_jump && (jump_addr[1:0] != 0)) begin
            fault = 1;
            fault_cause = 0;
        end
    end

    // Select the byte/halfword at writeback after RAM or MMIO has responded.
    wire [31:0] read_word = saved_mmio ? mmio_read_word : ram_read;
    reg [31:0] load_data;

    always_comb begin
        case (saved_rmem)
            // unsgigned 1 byte
            5'b00001: load_data = {24'h0, read_word[7:0]};
            5'b00010: load_data = {24'h0, read_word[15:8]};
            5'b00100: load_data = {24'h0, read_word[23:16]};
            5'b01000: load_data = {24'h0, read_word[31:24]};
            // signed 1 byte
            5'b10001: load_data = {{24{read_word[7]}}, read_word[7:0]};
            5'b10010: load_data = {{24{read_word[15]}}, read_word[15:8]};
            5'b10100: load_data = {{24{read_word[23]}}, read_word[23:16]};
            5'b11000: load_data = {{24{read_word[31]}}, read_word[31:24]};
            // unsigned 2 bytes
            5'b00011: load_data = {16'h0, read_word[15:0]};
            5'b01100: load_data = {16'h0, read_word[31:16]};
            // signed 2 bytes
            5'b10011: load_data = {{16{read_word[15]}}, read_word[15:0]};
            5'b11100: load_data = {{16{read_word[31]}}, read_word[31:16]};
            // 4 bytes
            5'b01111: load_data = read_word;
            default: load_data = 0;
        endcase
    end

    assign ram_addr = (state == FETCH)
        ? pc[addr_width+1:2] : result[addr_width+1:2];
    wire ram_rd = (active && state == FETCH && fetch_valid) ||
                  (memory_active && !saved_mmio && |saved_rmem);
    wire ram_wr = memory_active && !saved_mmio && !saved_uart && |saved_wmem;

    assign ram_en = ram_rd || ram_wr;
    assign ram_wdata = saved_store_data;
    assign ram_wstrb = ram_wr ? saved_wmem : 4'b0;

    always_comb begin
        uart_en = memory_active && saved_uart;
        uart_tx_data = uart_en ? saved_store_data[7:0] : 8'b0;
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            state <= FETCH;
            pc <= 0;
            trap <= 0;
            trap_cause <= 0;
        end else if (!trap) begin
            case (state)
                FETCH: begin
                    if (fetch_valid) begin
                        state <= DECODE;
                    end else begin
                        trap <= 1;
                        trap_cause <= (pc[1:0] != 0) ? 4'd0 : 4'd1;
                    end
                end
                DECODE: begin
                    instruction <= inst;
                    a <= (rs1 == 0) ? 32'b0 : regfile[rs1];
                    b <= (rs2 == 0) ? 32'b0 : regfile[rs2];
                    state <= EXECUTE;
                end
                EXECUTE: begin
                    if (fault) begin
                        trap <= 1;
                        trap_cause <= fault_cause;
                    end else if (!div_wait) begin
                        result <= alu_out;
                        saved_next_pc <= next_pc;
                        saved_store_data <= store_data;
                        saved_wmem <= wmem;
                        saved_rmem <= rmem;
                        saved_write_back <= is_write_back;
                        saved_mmio <= AXI_MMIO && (is_load || is_store) &&
                                      ((alu_out & MMIO_MASK) == UART_MMIO_BASE);
                        saved_uart <= legacy_uart;
                        state <= (is_load || is_store || legacy_uart) ? MEMORY : WRITEBACK;
                    end
                end
                MEMORY: begin
                    if (!mmio_wait) begin
                        if (saved_mmio && mmio_error) begin
                            trap <= 1;
                            trap_cause <= mmio_write ? 4'd7 : 4'd5;
                        end else if (|saved_rmem) begin
                            if (saved_mmio) mmio_read_word <= mmio_rdata;
                            state <= WRITEBACK;
                        end else begin
                            pc <= saved_next_pc;
                            state <= FETCH;
                        end
                    end
                end
                WRITEBACK: begin
                    if (saved_write_back && rd != 0)
                        regfile[rd] <= (|saved_rmem) ? load_data : result;
                    pc <= saved_next_pc;
                    state <= FETCH;
                end
                default: state <= FETCH;
            endcase
        end
    end
endmodule
