`default_nettype none
`include "define.sv"

// CPU12：IF → ID → EX/MEM/WBの3段構成です。
// 実行段の最終結果をIDへ転送し、次の立ち上がりで後続命令のオペランドとして保持します。

module riscv #(
    parameter AXI_MMIO = 1'b0
)(
    clk,
    reset,
    uart_en,
    uart_tx_data,
    imem_reset,
    imem_interrupt,
    imem_jump,
    imem_stall,
    imem_pc,
    imem_inst,
    dmem_store,
    dmem_load,
    dmem_addr,
    dmem_write_mask,
    dmem_write_data,
    dmem_read_data,
    mmio_valid,
    mmio_write,
    mmio_addr,
    mmio_wdata,
    mmio_wstrb,
    mmio_ready,
    mmio_error,
    mmio_rdata
);

    // AXI UART Liteのアドレス範囲は0x20000000～0x2000ffff。
    localparam [31:0] MMIO_BASE = 32'h20000000;
    localparam [31:0] MMIO_MASK = 32'hffff0000;

    // 外部メモリとの接続。クロック同期・非同期の動作は各メモリ側で維持します。
    output wire imem_reset;
    output wire imem_interrupt;
    output wire imem_jump;
    output wire imem_stall;
    output wire [31:0] imem_pc;
    input wire [31:0] imem_inst;
    // EXのMMIO要求は応答まで保持し、RAM側には発行しません。
    reg mmio_access;
    wire mmio_wait = mmio_access && !mmio_ready;
    wire div_instruction = valid_ex && (i_div || i_divu || i_rem || i_remu);
    wire div_busy, div_done;
    wire [31:0] div_quotient, div_remainder;
    wire div_wait = div_instruction && !div_done;
    wire execute_wait = mmio_wait || div_wait;

    mdiv divider (
        .clk(clk),
        .reset(reset),
        .start(div_wait && !div_busy && !reset && !is_exception),
        .signed_op(i_div || i_rem),
        .dividend(a),
        .divisor(b),
        .busy(div_busy),
        .done(div_done),
        .quotient(div_quotient),
        .remainder(div_remainder)
    );

    assign mmio_valid = mmio_access;
    assign mmio_write = i_sb || i_sh || i_sw;
    assign mmio_addr = {alu_out[31:2], 2'b00};
    assign mmio_wdata = store_data;
    assign mmio_wstrb = wmem;

    output wire mmio_valid, mmio_write;
    output wire [31:0] mmio_addr, mmio_wdata;
    output wire [3:0] mmio_wstrb;
    input wire mmio_ready, mmio_error;
    input wire [31:0] mmio_rdata;

    output wire dmem_store;
    output wire dmem_load;
    output wire [31:0] dmem_addr;
    output wire [3:0] dmem_write_mask;
    output wire [31:0] dmem_write_data;
    input wire [31:0] dmem_read_data;


    input wire clk;
    input wire reset;
    output reg uart_en;
    output reg [7:0] uart_tx_data;
    reg [31:0] fault_value;
    wire timer_mmio = (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                       alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4);
    wire ram_read = !reset && !is_exception && ((is_load && !timer_mmio) || is_atomic);
    wire ram_write = !reset && !is_exception &&
        ((is_store && !timer_mmio) ||
         (is_atomic && !i_lr && (!i_sc || (reservation_valid && reservation_reg == a))));
    reg valid_ex;


    // 実装済みCSRのアドレス表。未対応アドレスは不正命令例外にします。
    function automatic csr_supported(input [11:0] addr);
        case (addr)
            MSTATUS_ADDR, MIE_ADDR, MTVEC_ADDR, MEPC_ADDR, MCAUSE_ADDR, MTVAL_ADDR, MIP_ADDR,
                PMPCFG0, PMPCFG1, PMPCFG2, PMPCFG3, PMPADDR0, PMPADDR1, PMPADDR2, PMPADDR3,
                PMPADDR4, PMPADDR5, PMPADDR6, PMPADDR7, PMPADDR8, PMPADDR9, PMPADDR10, PMPADDR11,
                PMPADDR12, PMPADDR13, PMPADDR14, PMPADDR15:
            csr_supported = 1;
            default: csr_supported = 0;
        endcase
    endfunction

    // 複数の異常条件が成立した場合に、報告する例外の優先順位を決めます。
    function [3:0] ex_order(input [4:0] ex_code);
        begin
            case (ex_code)
                BREAKPOINT: ex_order = 10;
                INSTRUCTION_PAGE_FAULT: ex_order = 9;
                INSTRUCTION_ACCESS_FAULT: ex_order = 8;
                ILLEGAL_INSTRUCTION, INSTRUCTION_ADDR_MISSALIGN, ECALL_ENVIROMENT_FROM_U,
                    ECALL_ENVIROMENT_FROM_S, ECALL_ENVIROMENT_FROM_M, BREAKPOINT:
                ex_order = 7;
                STORE_AMO_ADDR_MISSALIGN, LOAD_ADDR_MISSALIGNED: ex_order = 6;
                LOAD_PAGE_FAULT, STORE_AMO_PAGE_FAULT: ex_order = 5;
                LOAD_ACCESS_FAULT, STORE_AMO_ACCESS_FAULT: ex_order = 4;
                default: ex_order = 0;
            endcase
        end
    endfunction

    reg [31:0] pc = 0;
    reg [31:0] jump_addr = 0;
    reg is_jump = 0;

    wire [31:0] timer_int_addr = (csr_reg.mtvec.mode == VECTOR_MODE) ?
        {csr_reg.mtvec.base_addr, 2'b00} + 28 : {csr_reg.mtvec.base_addr, 2'b00};
    wire [31:0] exception_addr = {csr_reg.mtvec.base_addr, 2'b00};
    wire [31:0] pc_plus = pc + 4;
    reg [31:0] next_pc;

    always_comb begin
        if (is_exception) next_pc = exception_addr;
        else if (raise_timer_interrupt) next_pc = timer_int_addr;
        else if (is_mret) next_pc = csr_reg.mepc;
        else if (is_jump) next_pc = jump_addr;
        else next_pc = pc_plus;
    end

    // pc
    always_ff @(posedge clk) begin
        if (reset) pc <= 0;
        else if (!execute_wait) pc <= next_pc;
    end

    // IFで命令を同期読み出しし、IDでレジスタ読み出しとEXからの転送を選択します。
    wire [31:0] inst_id;
    reg  [31:0] inst;
    reg [31:0] pc_id, pc_plus_id;
    reg [31:0] pc_ex, pc_plus_ex;
    reg valid_id;
    reg [31:0] a_ex, b_ex;
    wire redirect = is_exception || raise_timer_interrupt || is_mret || is_jump;
    // メモリ本体はtop.svで生成し、ここでは要求・応答だけを接続します。
    assign imem_reset = reset;
    assign imem_interrupt = redirect;
    assign imem_jump = 1'b0;
    assign imem_stall = execute_wait;
    assign imem_pc = pc;
    assign inst_id = imem_inst;

    wire [4:0] rs1_id = inst_id[19:15];
    wire [4:0] rs2_id = inst_id[24:20];
    // 通常のALU結果だけでなく、ロード・CSR旧値・AMO旧値・SC結果も転送します。
    // 例外命令やx0宛ての命令は転送元にしません。
    wire result_valid = valid_ex && !reset && !is_exception && (rd != 0) &&
        (is_write_back || is_csr || is_atomic);
    wire [31:0] final_result = is_csr ? csr_old : is_atomic ?
        (i_sc ? ((reservation_valid && reservation_reg == a) ? 0 : 1) : mem_out) : write_back_data;
    wire [31:0]
        a_id = (rs1_id == 0) ? 0 : (result_valid && rd == rs1_id) ? final_result : regfile[rs1_id];
    wire [31:0]
        b_id = (rs2_id == 0) ? 0 : (result_valid && rd == rs2_id) ? final_result : regfile[rs2_id];

    // 制御移行ではIF/IDの後続2命令を破棄します。
    // データ依存は最終結果の転送で解決し、通常の依存によるストールは挿入しません。
    always_ff @(posedge clk) begin
        if (reset || redirect) begin
            valid_id <= 0;
            pc_id <= 0;
            pc_plus_id <= 0;
            valid_ex <= 0;
            pc_ex <= 0;
            pc_plus_ex <= 0;
            inst <= 32'h00000013;
            a_ex <= 0;
            b_ex <= 0;
        end else if (!execute_wait) begin
            valid_id <= 1;
            pc_id <= pc;
            pc_plus_id <= pc_plus;
            valid_ex <= valid_id;
            pc_ex <= pc_id;
            pc_plus_ex <= pc_plus_id;
            inst <= inst_id;
            a_ex <= a_id;
            b_ex <= b_id;
        end
    end

    // 命令の分解：opcode/functで命令を識別し、即値は命令形式に応じて符号拡張します。
    wire [6:0] opcode = inst[6:0];
    wire [2:0] funct3 = inst[14:12];
    wire [6:0] funct7 = inst[31:25];
    wire [4:0] rd = inst[11:7];
    wire [4:0] rs1 = inst[19:15];
    wire [4:0] rs2 = inst[24:20];
    wire [4:0] rs3 = inst[31:27];
    wire [4:0] shamt = inst[24:20];
    wire sign = inst[31];
    wire [11:0] imm = inst[31:20];

    wire [31:0] broffset = {{19{sign}}, inst[31], inst[7], inst[30:25], inst[11:8], 1'b0};
    wire [31:0] simm = {{20{sign}}, inst[31:20]};
    wire [31:0] stimm = {{20{sign}}, inst[31:25], inst[11:7]};
    wire [31:0] uimm = {inst[31:12], 12'h0};
    wire [31:0] jaloffset = {{11{sign}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0};
    wire [11:0] csr = inst[31:20];
    wire [31:0] zimm = {27'h0, inst[19:15]};

    wire i_auipc = (opcode == 7'b0010111);
    wire i_lui = (opcode == 7'b0110111);
    wire i_jal = (opcode == 7'b1101111);
    wire i_jalr = (opcode == 7'b1100111) & (funct3 == 3'b000);
    wire i_beq = (opcode == 7'b1100011) & (funct3 == 3'b000);
    wire i_bne = (opcode == 7'b1100011) & (funct3 == 3'b001);
    wire i_blt = (opcode == 7'b1100011) & (funct3 == 3'b100);
    wire i_bge = (opcode == 7'b1100011) & (funct3 == 3'b101);
    wire i_bltu = (opcode == 7'b1100011) & (funct3 == 3'b110);
    wire i_bgeu = (opcode == 7'b1100011) & (funct3 == 3'b111);
    wire i_lb = (opcode == 7'b0000011) & (funct3 == 3'b000);
    wire i_lh = (opcode == 7'b0000011) & (funct3 == 3'b001);
    wire i_lw = (opcode == 7'b0000011) & (funct3 == 3'b010);
    wire i_lbu = (opcode == 7'b0000011) & (funct3 == 3'b100);
    wire i_lhu = (opcode == 7'b0000011) & (funct3 == 3'b101);
    wire i_sb = (opcode == 7'b0100011) & (funct3 == 3'b000);
    wire i_sh = (opcode == 7'b0100011) & (funct3 == 3'b001);
    wire i_sw = (opcode == 7'b0100011) & (funct3 == 3'b010);
    wire i_addi = (opcode == 7'b0010011) & (funct3 == 3'b000);
    wire i_slti = (opcode == 7'b0010011) & (funct3 == 3'b010);
    wire i_sltiu = (opcode == 7'b0010011) & (funct3 == 3'b011);
    wire i_xori = (opcode == 7'b0010011) & (funct3 == 3'b100);
    wire i_ori = (opcode == 7'b0010011) & (funct3 == 3'b110);
    wire i_andi = (opcode == 7'b0010011) & (funct3 == 3'b111);
    wire i_slli = (opcode == 7'b0010011) & (funct3 == 3'b001) & (funct7 == 7'b0000000);
    wire i_srli = (opcode == 7'b0010011) & (funct3 == 3'b101) & (funct7 == 7'b0000000);
    wire i_srai = (opcode == 7'b0010011) & (funct3 == 3'b101) & (funct7 == 7'b0100000);
    wire i_add = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0000000);
    wire i_sub = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0100000);
    wire i_sll = (opcode == 7'b0110011) & (funct3 == 3'b001) & (funct7 == 7'b0000000);
    wire i_slt = (opcode == 7'b0110011) & (funct3 == 3'b010) & (funct7 == 7'b0000000);
    wire i_sltu = (opcode == 7'b0110011) & (funct3 == 3'b011) & (funct7 == 7'b0000000);
    wire i_xor = (opcode == 7'b0110011) & (funct3 == 3'b100) & (funct7 == 7'b0000000);
    wire i_srl = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0000000);
    wire i_sra = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0100000);
    wire i_or = (opcode == 7'b0110011) & (funct3 == 3'b110) & (funct7 == 7'b0000000);
    wire i_and = (opcode == 7'b0110011) & (funct3 == 3'b111) & (funct7 == 7'b0000000);

    wire i_fence = (opcode == 7'b0001111) & (rd == 5'b00000) & (funct3 == 3'b000) &
        (rs1 == 5'b00000) & (inst[31:28] == 4'b0000);
    wire i_fencei = (opcode == 7'b0001111) & (rd == 5'b00000) & (funct3 == 3'b001) &
        (rs1 == 5'b00000) & (imm == 12'b000000000000);
    wire i_ecall = (opcode == 7'b1110011) & (rd == 5'b00000) & (funct3 == 3'b000) &
        (rs1 == 5'b00000) & (imm == 12'b000000000000);
    wire i_ebreak = (opcode == 7'b1110011) & (rd == 5'b00000) & (funct3 == 3'b000) &
        (rs1 == 5'b00000) & (imm == 12'b000000000001);

    // Zicsr：レジスタ版3種類と即値版3種類。即値版はrs1欄を5ビット定数として使います。
    wire i_csrrw = (opcode == 7'b1110011) & (funct3 == 3'b001);
    wire i_csrrs = (opcode == 7'b1110011) & (funct3 == 3'b010);
    wire i_csrrc = (opcode == 7'b1110011) & (funct3 == 3'b011);
    wire i_csrrwi = (opcode == 7'b1110011) & (funct3 == 3'b101);
    wire i_csrrsi = (opcode == 7'b1110011) & (funct3 == 3'b110);
    wire i_csrrci = (opcode == 7'b1110011) & (funct3 == 3'b111);
    wire i_mret = (opcode == 7'b1110011) & (rd == 5'b00000) & (funct3 == 3'b000) &
        (rs1 == 5'b00000) & (imm == 12'b001100000010);

    // M拡張：乗算・除算・剰余。現在は組み合わせ回路で、内部の複数サイクル化はしていません。
    wire i_mul = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0000001);
    wire i_mulh = (opcode == 7'b0110011) & (funct3 == 3'b001) & (funct7 == 7'b0000001);
    wire i_mulhsu = (opcode == 7'b0110011) & (funct3 == 3'b010) & (funct7 == 7'b0000001);
    wire i_mulhu = (opcode == 7'b0110011) & (funct3 == 3'b011) & (funct7 == 7'b0000001);
    wire i_div = (opcode == 7'b0110011) & (funct3 == 3'b100) & (funct7 == 7'b0000001);
    wire i_divu = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0000001);
    wire i_rem = (opcode == 7'b0110011) & (funct3 == 3'b110) & (funct7 == 7'b0000001);
    wire i_remu = (opcode == 7'b0110011) & (funct3 == 3'b111) & (funct7 == 7'b0000001);

    // A拡張：AMOは旧値をrdへ返してRAMを更新、LR/SCは予約状態で書き込み可否を決めます。
    wire i_amoadd = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b00000);
    wire i_amoand = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b01100);
    wire i_amomax = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b10100);
    wire i_amomaxu = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b11100);
    wire i_amomin = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b10000);
    wire i_amominu = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b11000);
    wire i_amomor = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b01000);
    wire i_amoswap = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b00001);
    wire i_amoxor = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b00100);
    wire i_sc = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b00011);
    wire i_lr = (opcode == 7'b0101111) & (funct3 == 3'b010) & (rs3 == 5'b00010) & (rs2 == 0);

    reg [31:0] regfile[1:31];  // regfile[0] is zero register.
    wire [31:0] a = a_ex;  // index 0 is zero register, so return 0.
    wire [31:0] b = b_ex;  // index 0 is zero register, so return 0.

    // 実行制御：最初に出力を無効値へ戻し、該当命令の処理だけを有効にします。
    reg [31:0] store_data;
    reg [31:0] mem_addr;
    reg [3:0] wmem;
    reg [4:0] rmem;

    reg [63:0] mul;
    reg is_load;
    reg is_store;
    reg is_write_back;
    reg [31:0] alu_out;
    reg is_mret;
    reg is_csr;
    reg is_atomic;
    reg is_exception = 0;
    reg [30:0] exception_code = NOT_DEFINED;

    always_comb begin
        alu_out        = 0;
        mem_addr       = 0;
        is_write_back  = 0;
        wmem           = 0;
        rmem           = 0;
        store_data     = b;
        uart_en        = 0;
        uart_tx_data   = 0;
        jump_addr      = 0;
        mul            = 0;
        is_load        = 0;
        is_store       = 0;
        is_jump        = 0;
        is_mret        = 0;
        is_csr         = 0;
        is_atomic      = 0;
        is_exception   = 0;
        exception_code = NOT_DEFINED;
        fault_value    = inst;

        if (pc_ex[1:0] != 0) begin
            is_exception = 1;
            exception_code = (ex_order(INSTRUCTION_ADDR_MISSALIGN) > ex_order(exception_code)) ?
                INSTRUCTION_ADDR_MISSALIGN : exception_code;
        end  //else if(raise_timer_interrupt)begin
            //  is_load       = 0;
            //  is_store      = 0;
            //  is_csr        = 0;
            //  is_atomic     = 0;
            //  is_write_back = 0;
            //end
        else
        begin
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
                    if ({1'b0, a} < {1'b0, b}) alu_out = 1;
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

                i_xori: begin
                    alu_out = a ^ simm;
                    is_write_back = 1;
                end

                i_slti: begin
                    if ($signed(a) < $signed(simm)) alu_out = 1;
                    is_write_back = 1;
                end

                i_sltiu: begin
                    if ({1'b0, a} < {1'b0, simm}) alu_out = 1;
                    is_write_back = 1;
                end

                i_lw: begin  // load 4bytes
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = 5'b01111;
                    is_write_back = 1;
                    is_load = 1;
                    if (alu_out[1:0] != 2'b00) begin  // miss aligned
                        is_write_back = 0;
                        is_load = 0;
                        is_exception = 1;
                        exception_code = (ex_order(LOAD_ADDR_MISSALIGNED) > ex_order(exception_code)
                            ) ? LOAD_ADDR_MISSALIGNED : exception_code;
                    end else if (curr_cpu_mode != MACHINE_MODE &&
                                 (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                                  alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4)) begin
                        is_write_back = 0;
                        is_load = 0;
                        is_exception = 1;
                        exception_code = (ex_order(LOAD_ACCESS_FAULT) > ex_order(exception_code)) ?
                            LOAD_ACCESS_FAULT : exception_code;
                    end
                end

                i_lbu: begin  // load 1byte unsigned
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = 5'b00001 << alu_out[1:0];
                    is_write_back = 1;
                    is_load = 1;
                end

                i_lb: begin  // load 1byte
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = (5'b00001 << alu_out[1:0]) | 5'b10000;
                    is_write_back = 1;
                    is_load = 1;
                end

                i_lhu: begin  // load 2bytes unsigned
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = 5'b00011 << {alu_out[1], 1'b0};
                    is_write_back = 1;
                    is_load = 1;
                    if (alu_out[0]) begin  // miss aligned
                        is_write_back = 0;
                        is_load = 0;
                        is_exception = 1;
                        exception_code = (ex_order(LOAD_ADDR_MISSALIGNED) > ex_order(exception_code)
                            ) ? LOAD_ADDR_MISSALIGNED : exception_code;
                    end else if (curr_cpu_mode != MACHINE_MODE &&
                                 (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                                  alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4)) begin
                        is_write_back = 0;
                        is_load = 0;
                        is_exception = 1;
                        exception_code = (ex_order(LOAD_ACCESS_FAULT) > ex_order(exception_code)) ?
                            LOAD_ACCESS_FAULT : exception_code;
                    end
                end

                i_lh: begin  // load 2bytes
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = (5'b00011 << {alu_out[1], 1'b0}) | 5'b10000;
                    is_write_back = 1;
                    is_load = 1;
                    if (alu_out[0]) begin  // miss aligned
                        is_write_back = 0;
                        is_load = 0;
                        is_exception = 1;
                        exception_code = (ex_order(LOAD_ADDR_MISSALIGNED) > ex_order(exception_code)
                            ) ? LOAD_ADDR_MISSALIGNED : exception_code;
                    end else if (curr_cpu_mode != MACHINE_MODE &&
                                 (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                                  alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4)) begin
                        is_write_back = 0;
                        is_load = 0;
                        is_exception = 1;
                        exception_code = (ex_order(LOAD_ACCESS_FAULT) > ex_order(exception_code)) ?
                            LOAD_ACCESS_FAULT : exception_code;
                    end
                end

                i_sb: begin  // 1 byte store
                    alu_out  = a + stimm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    wmem     = 4'b0001 << alu_out[1:0];  // Which Byte position is it stored to?
                    is_store = 1;

                    case (wmem)
                        4'b0001: store_data = {24'b0, b[7:0]};
                        4'b0010: store_data = {16'b0, b[7:0], 8'b0};
                        4'b0100: store_data = {8'b0, b[7:0], 16'b0};
                        4'b1000: store_data = {b[7:0], 24'b0};
                        default: store_data = 0;
                    endcase

                    if (!AXI_MMIO && (alu_out == UART_TX_ADDR)) begin
                        is_store = 0;
                        uart_en = 1;
                        uart_tx_data = store_data[7:0];
                    end
                end

                i_sh: begin  // 2 bytes store
                    alu_out = a + stimm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    wmem = 4'b0011 << {alu_out[1], 1'b0};  // Which Byte position is it sorted to?
                    is_store = 1;

                    case (wmem)
                        4'b0011: store_data = {16'b0, b[15:0]};
                        4'b1100: store_data = {b[15:0], 16'b0};
                        default: store_data = 0;
                    endcase
                    if (alu_out[0]) begin  // miss aligned
                        is_store = 0;
                        is_exception = 1;
                        exception_code = (ex_order(STORE_AMO_ADDR_MISSALIGN) >
                                          ex_order(exception_code)) ? STORE_AMO_ADDR_MISSALIGN :
                            exception_code;
                    end else if (curr_cpu_mode != MACHINE_MODE &&
                                 (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                                  alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4)) begin
                        is_store = 0;
                        is_exception = 1;
                        exception_code = (ex_order(STORE_AMO_ACCESS_FAULT) > ex_order(exception_code
                                          )) ? STORE_AMO_ACCESS_FAULT : exception_code;
                    end
                end

                i_sw: begin  // 4バイトのワード読み出し store
                    alu_out  = a + stimm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    wmem     = 4'b1111;  // Which Byte position is it sorted to?
                    is_store = 1;
                    if (alu_out[1:0] != 2'b00) begin  // miss aligned
                        is_store = 0;
                        is_exception = 1;
                        exception_code = (ex_order(STORE_AMO_ADDR_MISSALIGN) >
                                          ex_order(exception_code)) ? STORE_AMO_ADDR_MISSALIGN :
                            exception_code;
                    end else if (curr_cpu_mode != MACHINE_MODE &&
                                 (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                                  alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4)) begin
                        is_store = 0;
                        is_exception = 1;
                        exception_code = (ex_order(STORE_AMO_ACCESS_FAULT) > ex_order(exception_code
                                          )) ? STORE_AMO_ACCESS_FAULT : exception_code;
                    end
                end

                i_beq: begin
                    if (a == b) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                i_bne: begin
                    if (a != b) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                i_blt: begin
                    if ($signed(a) < $signed(b)) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                i_bge: begin
                    if ($signed(a) >= $signed(b)) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                i_bltu: begin
                    if ({1'b0, a} < {1'b0, b}) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                i_bgeu: begin
                    if ({1'b0, a} >= {1'b0, b}) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                i_auipc: begin
                    alu_out = pc_ex + uimm;
                    is_write_back = 1;
                end

                i_lui: begin
                    alu_out = uimm;
                    is_write_back = 1;
                end

                i_jal: begin
                    alu_out       = pc_plus_ex;  // set pc_ex+4 to link register
                    is_write_back = 1;
                    jump_addr     = pc_ex + jaloffset;
                    is_jump       = 1;
                end

                i_jalr: begin
                    alu_out       = pc_plus_ex;  // set pc_ex+4 to link register
                    is_write_back = 1;
                    jump_addr     = (a + simm) & 32'hfffffffe;
                    is_jump       = 1;
                end

                i_mul: begin
                    mul = $signed(a) * $signed(b);
                    alu_out = mul[31:0];
                    is_write_back = 1;
                end

                i_mulh: begin
                    mul = $signed({{32{a[31]}}, a}) * $signed({{32{b[31]}}, b});
                    alu_out = mul[63:32];
                    is_write_back = 1;
                end

                i_mulhsu: begin
                    mul = $signed({{32{a[31]}}, a}) * $signed({32'b0, b});
                    alu_out = mul[63:32];
                    is_write_back = 1;
                end

                i_mulhu: begin
                    mul = a * b;
                    alu_out = mul[63:32];
                    is_write_back = 1;
                end

                i_div, i_divu, i_rem, i_remu: begin
                    alu_out = (i_rem || i_remu) ? div_remainder : div_quotient;
                    is_write_back = div_done;
                end

                i_csrrw, i_csrrs, i_csrrc, i_csrrwi, i_csrrsi, i_csrrci: begin
                    is_csr = 1;
                    if (curr_cpu_mode != MACHINE_MODE || !csr_supported(csr)) begin
                        is_csr = 0;
                        is_exception = 1;
                        exception_code = (ex_order(ILLEGAL_INSTRUCTION) > ex_order(exception_code))
                            ? ILLEGAL_INSTRUCTION : exception_code;
                    end
                end

                i_mret: begin
                    if (curr_cpu_mode == MACHINE_MODE) is_mret = 1;
                    else begin
                        is_exception   = 1;
                        exception_code = ILLEGAL_INSTRUCTION;
                    end
                end

                i_amoadd, i_amoand, i_amomax, i_amomaxu, i_amomin, i_amominu, i_amomor, i_amoswap,
                    i_amoxor, i_sc, i_lr: begin
                    is_atomic = 1;
                    mem_addr = {2'b0, a[31:2]};
                    wmem = 4'b1111;
                    if (a[1:0] != 0) begin
                        is_exception = 1;
                        exception_code = i_lr ? LOAD_ADDR_MISSALIGNED : STORE_AMO_ADDR_MISSALIGN;
                        fault_value = a;
                    end

                end

                i_ecall: begin
                    is_exception = 1;
                    if (curr_cpu_mode == MACHINE_MODE)
                        exception_code = (ex_order(
                            ECALL_ENVIROMENT_FROM_M
                        ) > ex_order(
                            exception_code
                        )) ? ECALL_ENVIROMENT_FROM_M : exception_code;
                    else if (curr_cpu_mode == USER_MODE)
                        exception_code = (ex_order(
                            ECALL_ENVIROMENT_FROM_U
                        ) > ex_order(
                            exception_code
                        )) ? ECALL_ENVIROMENT_FROM_U : exception_code;
                end

                i_ebreak: begin
                    is_exception = 1;
                    exception_code = (ex_order(BREAKPOINT) > ex_order(exception_code)) ?
                        BREAKPOINT : exception_code;
                end

                i_fence, i_fencei: begin
                end
                default: begin
                    is_exception   = 1;
                    exception_code = ILLEGAL_INSTRUCTION;
                end
            endcase
        end


        if (!is_exception && (is_load || is_store) && !timer_mmio && !(AXI_MMIO && ((alu_out & MMIO_MASK) == MMIO_BASE)) &&
            (alu_out < DATA_BYTE_START || alu_out >= DATA_BYTE_END)) begin
            is_exception = 1;
            exception_code = is_store ? STORE_AMO_ACCESS_FAULT : LOAD_ACCESS_FAULT;
            fault_value = alu_out;
        end
        if (!is_exception && (is_load || is_store) && timer_mmio &&
            (curr_cpu_mode != MACHINE_MODE || !(i_lw || i_sw))) begin
            is_exception = 1;
            exception_code = is_store ? STORE_AMO_ACCESS_FAULT : LOAD_ACCESS_FAULT;
            fault_value = alu_out;
        end
        if (!is_exception && is_atomic && (a < DATA_BYTE_START || a >= DATA_BYTE_END)) begin
            is_exception = 1;
            exception_code = i_lr ? LOAD_ACCESS_FAULT : STORE_AMO_ACCESS_FAULT;
            fault_value = a;
        end
        if (!is_exception && is_jump && jump_addr[1:0] != 0) begin
            is_exception = 1;
            exception_code = INSTRUCTION_ADDR_MISSALIGN;
            fault_value = jump_addr;
        end
        if (pc_ex >= INST_BYTE_END || pc_ex[1:0] != 0) begin
            is_exception = 1;
            exception_code = (pc_ex[1:0] != 0) ? INSTRUCTION_ADDR_MISSALIGN :
                INSTRUCTION_ACCESS_FAULT;
            fault_value = pc_ex;
        end
        if (is_exception &&
            (exception_code == LOAD_ADDR_MISSALIGNED || exception_code == STORE_AMO_ADDR_MISSALIGN))
            fault_value = is_atomic ? a : alu_out;
        mmio_access = !reset && valid_ex && !is_exception &&
                      (is_load || is_store) && !timer_mmio && (AXI_MMIO && ((alu_out & MMIO_MASK) == MMIO_BASE));
        if (mmio_access && mmio_ready && mmio_error) begin
            is_exception = 1;
            exception_code = is_store ? STORE_AMO_ACCESS_FAULT : LOAD_ACCESS_FAULT;
            fault_value = alu_out;
        end
        if (reset || !valid_ex) begin
            is_exception   = 0;
            exception_code = NOT_DEFINED;
        end
        if (reset || is_exception || !valid_ex) begin
            is_write_back = 0;
            is_store = 0;
            is_load = 0;
            is_atomic = 0;
            is_csr = 0;
            is_mret = 0;
            is_jump = 0;
            wmem = 0;
            rmem = 0;
            uart_en = 0;
            uart_tx_data = 0;
        end
    end

    wire [31:0] mem_out;

    // store/load
    // メモリ本体はtop.svで生成し、ここでは要求・応答だけを接続します。
    assign dmem_store = ram_write && !mmio_access;
    assign dmem_load = ram_read && !mmio_access;
    assign dmem_addr = mem_addr;
    assign dmem_write_mask = wmem;
    assign dmem_write_data = is_atomic ? atomic_store_data : store_data;
    assign mem_out = mmio_access ? mmio_rdata : dmem_read_data;

    // AMOの更新値を選択します。アドレス・アクセス制御と分け、読み出しデータとの循環を避けます。
    // rdへ返すのはこの更新値ではなく、更新前のmem_outです。
    reg [31:0] atomic_store_data;
    always_comb begin
        case (1'b1)
            i_amoadd:  atomic_store_data = mem_out + b;
            i_amoand:  atomic_store_data = mem_out & b;
            i_amomax:  atomic_store_data = ($signed(mem_out) > $signed(b)) ? mem_out : b;
            i_amomaxu: atomic_store_data = (mem_out > b) ? mem_out : b;
            i_amomin:  atomic_store_data = ($signed(mem_out) < $signed(b)) ? mem_out : b;
            i_amominu: atomic_store_data = (mem_out < b) ? mem_out : b;
            i_amomor:  atomic_store_data = mem_out | b;
            i_amoxor:  atomic_store_data = mem_out ^ b;
            default:   atomic_store_data = b;
        endcase
    end

    reg [31:0] load_data;

    always_comb begin
        case (rmem)
            // 1バイトのゼロ拡張
            5'b00001: load_data = {24'h0, mem_out[7:0]};
            5'b00010: load_data = {24'h0, mem_out[15:8]};
            5'b00100: load_data = {24'h0, mem_out[23:16]};
            5'b01000: load_data = {24'h0, mem_out[31:24]};
            // 1バイトの符号拡張
            5'b10001: load_data = {{24{mem_out[7]}}, mem_out[7:0]};
            5'b10010: load_data = {{24{mem_out[15]}}, mem_out[15:8]};
            5'b10100: load_data = {{24{mem_out[23]}}, mem_out[23:16]};
            5'b11000: load_data = {{24{mem_out[31]}}, mem_out[31:24]};
            // 2バイトのゼロ拡張
            5'b00011: load_data = {16'h0, mem_out[15:0]};
            5'b01100: load_data = {16'h0, mem_out[31:16]};
            // 2バイトの符号拡張
            5'b10011: load_data = {{16{mem_out[15]}}, mem_out[15:0]};
            5'b11100: load_data = {{16{mem_out[31]}}, mem_out[31:16]};
            // 4 bytes
            5'b01111: load_data = mem_out;
            default:  load_data = 0;
        endcase
    end

    // MTIPは「割り込みを受け付けた記録」ではなく、タイマー比較による保留状態です。
    wire timer_pending = (mtime >= mtimecmp);
    // 有効な実行命令があるときに割り込みを受理します。バブルを命令として扱いません。
    // 実行命令は完了し、分岐先または実行命令の次PCから復帰できるようにします。
    wire raise_timer_interrupt =
        !reset && valid_ex && !is_exception && !is_csr && !is_mret && !execute_wait && timer_pending &&
        csr_reg.mie.mtie && ((curr_cpu_mode != MACHINE_MODE) || csr_reg.mstatus.mie);
    reg [63:0] mtime = 0;
    reg [63:0] mtimecmp = 0;
    // 予約は単一CPU・専用RAMを対象とします。外部DMA等の書き込みは監視していません。
    reg reservation_valid = 0;
    reg [31:0] reservation_reg = 0;

    // RV32では64ビットタイマーを下位・上位の2ワードに分けて読み書きします。
    // mtimeは割り込み許可に関係なく進み、ソフトウェアからの書き込みを優先します。
    always_ff @(posedge clk) begin
        if (reset) begin
            mtime <= 0;
            mtimecmp <= 0;
        end else begin
            mtime <= mtime + 1;
            if (is_store) begin
                case (alu_out)
                    MTIME_ADDR: mtime <= {mtime[63:32], store_data};
                    MTIME_ADDR + 4: mtime <= {store_data, mtime[31:0]};
                    MTIMECMP_ADDR: mtimecmp[31:0] <= store_data;
                    MTIMECMP_ADDR + 4: mtimecmp[63:32] <= store_data;
                    default: begin
                    end
                endcase
            end
        end
    end

    // CSRの状態保持。例外進入・割り込み進入・MRET・CSR書き込みの順に処理します。
    csr_reg_t csr_reg = 0;

    reg [1:0] curr_cpu_mode = MACHINE_MODE;

    reg [31:0] csr_old, csr_new, csr_new_status;
    // CSRRW/CSRRWIでrd=x0なら読み出しを抑止します。
    wire csr_read_enable = is_csr && !((i_csrrw || i_csrrwi) && rd == 0);
    // CSRRS/CSRRCはrs1=x0、即値版は即値0なら書き込み自体を抑止します。
    wire csr_write_enable = is_csr &&
        (i_csrrw || i_csrrwi || ((i_csrrs || i_csrrc || i_csrrsi || i_csrrci) && rs1 != 0));
    always_comb begin
        csr_old = 0;
        case (csr)
            MSTATUS_ADDR: csr_old = csr_reg.mstatus;
            MIE_ADDR: csr_old = csr_reg.mie;
            MTVEC_ADDR: csr_old = csr_reg.mtvec;
            MEPC_ADDR: csr_old = csr_reg.mepc;
            MCAUSE_ADDR: csr_old = csr_reg.mcause;
            MTVAL_ADDR: csr_old = csr_reg.mtval;
            MIP_ADDR: csr_old = timer_pending ? 32'h80 : 0;
            default: csr_old = 0;
        endcase
        if (!csr_read_enable) csr_old = 0;
        csr_new = csr_old;
        case (1'b1)
            i_csrrw:  csr_new = a;
            i_csrrs:  csr_new = csr_old | a;
            i_csrrc:  csr_new = csr_old & ~a;
            i_csrrwi: csr_new = zimm;
            i_csrrsi: csr_new = csr_old | zimm;
            i_csrrci: csr_new = csr_old & ~zimm;
            default: begin
            end
        endcase
        // 実装するmstatusビットはMIE/MPIE/MPPだけ。未対応の特権モード指定はUへ丸めます。
        csr_new_status = csr_new & 32'h1888;
        if (csr_new[12:11] != MACHINE_MODE) csr_new_status[12:11] = USER_MODE;
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            curr_cpu_mode <= MACHINE_MODE;  // machine mode
            csr_reg <= 0;
        end else if (is_exception) begin
            curr_cpu_mode                 <= MACHINE_MODE;
            csr_reg.mstatus.mpp           <= curr_cpu_mode;
            csr_reg.mstatus.mie           <= 0;  // interrupt is not supported when exception.
            csr_reg.mstatus.mpie          <= csr_reg.mstatus.mie;
            csr_reg.mcause.interrupt      <= 0;
            csr_reg.mepc                  <= pc_ex;
            csr_reg.mtval                 <= fault_value;
            csr_reg.mcause.exception_code <= exception_code;
        end else if (raise_timer_interrupt) begin
            curr_cpu_mode                 <= MACHINE_MODE;
            csr_reg.mstatus.mpp           <= curr_cpu_mode;
            csr_reg.mstatus.mie           <= 0;  // nested interrupt is not supported.
            csr_reg.mstatus.mpie          <= csr_reg.mstatus.mie;
            csr_reg.mcause.interrupt      <= 1;
            csr_reg.mcause.exception_code <= MACHINE_TIMER_INTERRUPT;
            csr_reg.mepc                  <= is_jump ? jump_addr : pc_plus_ex;
        end else if (is_mret) begin
            curr_cpu_mode        <= csr_reg.mstatus.mpp;
            csr_reg.mstatus.mie  <= csr_reg.mstatus.mpie;
            csr_reg.mstatus.mpie <= 1;  // enable insterrupt again
            // 復帰後のMPPは最下位の実装モードへ戻します。mepc/mcauseはここでは消しません。
            csr_reg.mstatus.mpp  <= USER_MODE;

        end else if (csr_write_enable) begin
            case (csr)
                MSTATUS_ADDR: csr_reg.mstatus <= csr_new_status;
                MIE_ADDR: csr_reg.mie <= csr_new & 32'h80;
                MTVEC_ADDR: csr_reg.mtvec <= {csr_new[31:2], 1'b0, (csr_new[1:0] == 1)};
                MEPC_ADDR: csr_reg.mepc <= csr_new & 32'hfffffffc;
                MCAUSE_ADDR: csr_reg.mcause <= csr_new;
                MTVAL_ADDR: csr_reg.mtval <= csr_new;
                // MTIPは比較結果から読み出すため書き込み不可。PMPはエントリ数0なので書き込みを無視します。
                default: begin
                end
            endcase
        end
    end

    reg [31:0] write_back_data;

    // 通常ロードとタイマーMMIOの返却値を選びます。CSR・AMOの返却経路は別に扱います。
    always_comb begin
        if (is_load) begin
            if (alu_out == MTIME_ADDR) write_back_data = mtime[31:0];
            else if (alu_out == MTIME_ADDR + 4) write_back_data = mtime[63:32];
            else if (alu_out == MTIMECMP_ADDR) write_back_data = mtimecmp[31:0];
            else if (alu_out == MTIMECMP_ADDR + 4) write_back_data = mtimecmp[63:32];
            else write_back_data = load_data;
        end else write_back_data = alu_out;
    end

    // 命令結果の確定：x0への書き込みは捨て、CSRは更新前の値、AMOはRAMの旧値を返します。
    always_ff @(posedge clk) begin
        if (reset) begin
            reservation_reg   <= 0;
            reservation_valid <= 0;
        end else if (!is_exception && !execute_wait) begin
            // 通常ストアとSC/AMOで予約を破棄。SCは失敗しても予約を消費します。
            if (is_store || (is_atomic && !i_lr)) reservation_valid <= 0;
            if (is_write_back && (rd != 0)) begin  // rd = 0 is zero register, so cannot write back.
                regfile[rd] <= write_back_data;
            end else if (is_csr) begin
                if (rd != 0) regfile[rd] <= csr_old;
            end else if (is_atomic) begin
                case (1'b1)
                    i_amoadd, i_amoand, i_amomax, i_amomaxu, i_amomin, i_amominu, i_amomor,
                        i_amoswap, i_amoxor:
                    if (rd != 0) regfile[rd] <= mem_out;
                    i_sc: begin
                        if (rd != 0)
                            regfile[rd] <= (reservation_valid && reservation_reg == a) ? 0 : 1;
                    end
                    i_lr: begin
                        reservation_reg   <= a;
                        reservation_valid <= 1;
                        if (rd != 0) regfile[rd] <= mem_out;
                    end  // x[rs1]
                    default: ;
                endcase
            end
        end
    end

endmodule
