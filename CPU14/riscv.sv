`default_nettype none
`include "define.sv"

// CPU13：IF → ID → EX → MEM → WBの5段構成です。
// 分岐はIDで判定し、通常命令は段間転送、CSR・AMO・MMIOは直列化して処理します。

module riscv #(
    parameter AXI_MMIO = 1'b0
) (
    input wire clk,
    input wire reset,
    input wire clock_enable,
    output wire uart_en,
    output wire [7:0] uart_tx_data,

    output wire imem_reset,
    output wire imem_jump,
    output wire imem_stall,
    output wire [31:0] imem_pc,
    input wire [31:0] inst_de,

    output wire dmem_load,
    output wire dmem_store,
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_write_data,
    output wire [3:0] dmem_write_mask,
    input wire [31:0] ram_data,
    output wire dmem_atomic_read,
    output wire dmem_atomic_write,
    output wire [31:0] dmem_atomic_addr,
    output wire [31:0] dmem_atomic_data,
    input wire [31:0] mem_out,

    output wire mmio_valid, mmio_write,
    output wire [31:0] mmio_addr, mmio_wdata,
    output wire [3:0] mmio_wstrb,
    input wire mmio_ready, mmio_error,
    input wire [31:0] mmio_rdata
);
    // EXのMMIO要求は応答まで保持し、RAM側には発行しません。
    reg mmio_access;
    wire mmio_wait = mmio_access && !mmio_ready;
    assign mmio_valid = mmio_access && !valid_mem && !valid_wb;
    assign mmio_write = ex.i_sb || ex.i_sh || ex.i_sw;
    assign mmio_addr = {alu_out[31:2], 2'b00};
    assign mmio_wdata = store_data;
    assign mmio_wstrb = wmem;

    reg uart_en_ex;
    reg [7:0] uart_data_ex;
    reg [31:0] fault_value;
    wire timer_mmio = (alu_out == MTIME_ADDR || alu_out == MTIME_ADDR + 4 ||
                       alu_out == MTIMECMP_ADDR || alu_out == MTIMECMP_ADDR + 4);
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

    reg [31:0] pc, pc_de, pc_ex;
    reg [31:0] inst;
    reg valid_de, valid_ex;
    reg [31:0] a_ex, b_ex;
    wire [31:0] pc_plus = pc_ex + 4;
    reg [31:0] jump_addr;
    reg is_jump;
    wire [31:0] exception_addr = {csr_reg.mtvec.base_addr, 2'b00};
    wire [31:0] timer_int_addr = exception_addr +
        (csr_reg.mtvec.mode == 2'b01 ? 32'd28 : 32'd0);

    reg [31:0] pc_mem, pc_wb;
    reg valid_mem, valid_wb, load_mem, store_mem, wb_mem, wb_wb;
    reg [4:0] rd_mem, rd_wb;
    reg [31:0] result_mem, address_mem, store_mem_data, result_wb;
    reg [3:0] mask_mem;
    reg [4:0] read_mask_mem, read_mask_wb;
    reg load_wb;
    wire [31:0] wb_result = load_wb ? extend_load(ram_data, read_mask_wb) : result_wb;
    function automatic [31:0] extend_load(input [31:0] word_data, input [4:0] mask);
        case (mask)
            1: extend_load = {24'b0, word_data[7:0]};
            2: extend_load = {24'b0, word_data[15:8]};
            4: extend_load = {24'b0, word_data[23:16]};
            8: extend_load = {24'b0, word_data[31:24]};
            17: extend_load = {{24{word_data[7]}}, word_data[7:0]};
            18: extend_load = {{24{word_data[15]}}, word_data[15:8]};
            20: extend_load = {{24{word_data[23]}}, word_data[23:16]};
            24: extend_load = {{24{word_data[31]}}, word_data[31:24]};
            3: extend_load = {16'b0, word_data[15:0]};
            12: extend_load = {16'b0, word_data[31:16]};
            19: extend_load = {{16{word_data[15]}}, word_data[15:0]};
            28: extend_load = {{16{word_data[31]}}, word_data[31:16]};
            15: extend_load = word_data;
            default: extend_load = 0;
        endcase
    endfunction

    wire [4:0] rs1_de = inst_de[19:15], rs2_de = inst_de[24:20];
    wire [6:0] op_de = inst_de[6:0];
    wire [2:0] funct3_de = inst_de[14:12];
    wire [6:0] funct7_de = inst_de[31:25];
    wire [4:0] funct5_de = inst_de[31:27];
    wire [4:0] rd_de = inst_de[11:7];
    wire [11:0] imm_de = inst_de[31:20];

    de_ex_pipeline_reg de;
    de_ex_pipeline_reg ex;

    // ID段で命令をデコードし、EX段に渡すフラグを作ります。
    always_comb begin
        de.i_auipc   = (op_de == 7'b0010111);
        de.i_lui     = (op_de == 7'b0110111);
        de.i_jal     = (op_de == 7'b1101111);
        de.i_jalr    = (op_de == 7'b1100111) & (funct3_de == 3'b000);
        de.i_beq     = (op_de == 7'b1100011) & (funct3_de == 3'b000);
        de.i_bne     = (op_de == 7'b1100011) & (funct3_de == 3'b001);
        de.i_blt     = (op_de == 7'b1100011) & (funct3_de == 3'b100);
        de.i_bge     = (op_de == 7'b1100011) & (funct3_de == 3'b101);
        de.i_bltu    = (op_de == 7'b1100011) & (funct3_de == 3'b110);
        de.i_bgeu    = (op_de == 7'b1100011) & (funct3_de == 3'b111);
        de.i_lb      = (op_de == 7'b0000011) & (funct3_de == 3'b000);
        de.i_lh      = (op_de == 7'b0000011) & (funct3_de == 3'b001);
        de.i_lw      = (op_de == 7'b0000011) & (funct3_de == 3'b010);
        de.i_lbu     = (op_de == 7'b0000011) & (funct3_de == 3'b100);
        de.i_lhu     = (op_de == 7'b0000011) & (funct3_de == 3'b101);
        de.i_sb      = (op_de == 7'b0100011) & (funct3_de == 3'b000);
        de.i_sh      = (op_de == 7'b0100011) & (funct3_de == 3'b001);
        de.i_sw      = (op_de == 7'b0100011) & (funct3_de == 3'b010);
        de.i_addi    = (op_de == 7'b0010011) & (funct3_de == 3'b000);
        de.i_slti    = (op_de == 7'b0010011) & (funct3_de == 3'b010);
        de.i_sltiu   = (op_de == 7'b0010011) & (funct3_de == 3'b011);
        de.i_xori    = (op_de == 7'b0010011) & (funct3_de == 3'b100);
        de.i_ori     = (op_de == 7'b0010011) & (funct3_de == 3'b110);
        de.i_andi    = (op_de == 7'b0010011) & (funct3_de == 3'b111);
        de.i_slli    = (op_de == 7'b0010011) & (funct3_de == 3'b001) & (funct7_de == 7'b0000000);
        de.i_srli    = (op_de == 7'b0010011) & (funct3_de == 3'b101) & (funct7_de == 7'b0000000);
        de.i_srai    = (op_de == 7'b0010011) & (funct3_de == 3'b101) & (funct7_de == 7'b0100000);
        de.i_add     = (op_de == 7'b0110011) & (funct3_de == 3'b000) & (funct7_de == 7'b0000000);
        de.i_sub     = (op_de == 7'b0110011) & (funct3_de == 3'b000) & (funct7_de == 7'b0100000);
        de.i_sll     = (op_de == 7'b0110011) & (funct3_de == 3'b001) & (funct7_de == 7'b0000000);
        de.i_slt     = (op_de == 7'b0110011) & (funct3_de == 3'b010) & (funct7_de == 7'b0000000);
        de.i_sltu    = (op_de == 7'b0110011) & (funct3_de == 3'b011) & (funct7_de == 7'b0000000);
        de.i_xor     = (op_de == 7'b0110011) & (funct3_de == 3'b100) & (funct7_de == 7'b0000000);
        de.i_srl     = (op_de == 7'b0110011) & (funct3_de == 3'b101) & (funct7_de == 7'b0000000);
        de.i_sra     = (op_de == 7'b0110011) & (funct3_de == 3'b101) & (funct7_de == 7'b0100000);
        de.i_or      = (op_de == 7'b0110011) & (funct3_de == 3'b110) & (funct7_de == 7'b0000000);
        de.i_and     = (op_de == 7'b0110011) & (funct3_de == 3'b111) & (funct7_de == 7'b0000000);

        de.i_fence   = (op_de == 7'b0001111) & (rd_de == 5'b00000) & (funct3_de == 3'b000) &
            (rs1_de == 5'b00000) & (inst_de[31:28] == 4'b0000);
        de.i_fencei  = (op_de == 7'b0001111) & (rd_de == 5'b00000) & (funct3_de == 3'b001) &
            (rs1_de == 5'b00000) & (imm_de == 12'b000000000000);
        de.i_ecall   = (op_de == 7'b1110011) & (rd_de == 5'b00000) & (funct3_de == 3'b000) &
            (rs1_de == 5'b00000) & (imm_de == 12'b000000000000);
        de.i_ebreak  = (op_de == 7'b1110011) & (rd_de == 5'b00000) & (funct3_de == 3'b000) &
            (rs1_de == 5'b00000) & (imm_de == 12'b000000000001);

        // Zicsr：レジスタ版3種類と即値版3種類。即値版はrs1欄を5ビット定数として使います。
        de.i_csrrw   = (op_de == 7'b1110011) & (funct3_de == 3'b001);
        de.i_csrrs   = (op_de == 7'b1110011) & (funct3_de == 3'b010);
        de.i_csrrc   = (op_de == 7'b1110011) & (funct3_de == 3'b011);
        de.i_csrrwi  = (op_de == 7'b1110011) & (funct3_de == 3'b101);
        de.i_csrrsi  = (op_de == 7'b1110011) & (funct3_de == 3'b110);
        de.i_csrrci  = (op_de == 7'b1110011) & (funct3_de == 3'b111);
        de.i_mret    = (op_de == 7'b1110011) & (rd_de == 5'b00000) & (funct3_de == 3'b000) &
            (rs1_de == 5'b00000) & (imm_de == 12'b001100000010);
        // M拡張：乗算・除算・剰余。
        de.i_mul     = (op_de == 7'b0110011) & (funct3_de == 3'b000) & (funct7_de == 7'b0000001);
        de.i_mulh    = (op_de == 7'b0110011) & (funct3_de == 3'b001) & (funct7_de == 7'b0000001);
        de.i_mulhsu  = (op_de == 7'b0110011) & (funct3_de == 3'b010) & (funct7_de == 7'b0000001);
        de.i_mulhu   = (op_de == 7'b0110011) & (funct3_de == 3'b011) & (funct7_de == 7'b0000001);
        de.i_div     = (op_de == 7'b0110011) & (funct3_de == 3'b100) & (funct7_de == 7'b0000001);
        de.i_divu    = (op_de == 7'b0110011) & (funct3_de == 3'b101) & (funct7_de == 7'b0000001);
        de.i_rem     = (op_de == 7'b0110011) & (funct3_de == 3'b110) & (funct7_de == 7'b0000001);
        de.i_remu    = (op_de == 7'b0110011) & (funct3_de == 3'b111) & (funct7_de == 7'b0000001);
        // A拡張：AMOは旧値をrdへ返してRAMを更新、LR/SCは予約状態で書き込み可否を決めます。
        de.i_amoadd  = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b00000);
        de.i_amoand  = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b01100);
        de.i_amomax  = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b10100);
        de.i_amomaxu = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b11100);
        de.i_amomin  = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b10000);
        de.i_amominu = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b11000);
        de.i_amomor  = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b01000);
        de.i_amoswap = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b00001);
        de.i_amoxor  = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b00100);
        de.i_sc      = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b00011);
        de.i_lr      = (op_de == 7'b0101111) & (funct3_de == 3'b010) & (funct5_de == 5'b00010) & (rs2_de == 0);

        // rs1 を使用する命令
        case (op_de)
            7'b1100111,  // JALR
            7'b1100011,  // BRANCH
            7'b0000011,  // LOAD
            7'b0100011,  // STORE
            7'b0010011,  // OP-IMM
            7'b0110011,  // OP (R-type / M-ext)
            7'b0101111:  // AMO / LR / SC：rs1はメモリアドレス
            de.uses_rs1 = 1'b1;
            7'b1110011:  // SYSTEM：CSRのレジスタ版だけrs1を使用
            de.uses_rs1 = (funct3_de != 3'b000) && (funct3_de[2] == 1'b0);
            default: de.uses_rs1 = 1'b0;
        endcase

        // rs2 を使用する命令
        case (op_de)
            7'b1100011,  // BRANCH
            7'b0100011,  // STORE
            7'b0110011:  // OP (R-type / M-ext)
            de.uses_rs2 = 1'b1;
            7'b0101111:  // AMO / SCは更新データを使用。LRは読み出しだけ
            de.uses_rs2 = !de.i_lr;
            default: de.uses_rs2 = 1'b0;
        endcase
    end

    wire branch_de = op_de == 7'h63;
    wire jal_de = de.i_jal;
    wire jalr_de = de.i_jalr;
    // CPU9_2と同じ信号名。条件分岐はrs1/rs2、JALRはrs1だけを使い、JALは使いません。
    wire j_uses_rs1 = branch_de || jalr_de;
    wire j_uses_rs2 = branch_de;
    // IDの分岐判定は、必要な先行結果がWBへ届くまで待ちます。WB結果はa_de/b_deへ転送します。
    wire branch_wait = valid_de &&
        ((valid_ex && rd != 0 && ((j_uses_rs1 && rd == rs1_de) || (j_uses_rs2 && rd == rs2_de))) ||
         (valid_mem && wb_mem && rd_mem != 0 &&
          ((j_uses_rs1 && rd_mem == rs1_de) || (j_uses_rs2 && rd_mem == rs2_de))));
    wire [31:0] a_de = rs1_de == 0 ?
        0 : (valid_wb && wb_wb && rd_wb == rs1_de) ? wb_result : regfile[rs1_de];
    wire [31:0] b_de = rs2_de == 0 ?
        0 : (valid_wb && wb_wb && rd_wb == rs2_de) ? wb_result : regfile[rs2_de];
    reg branch_taken;
    always_comb begin
        case (1'b1)
            de.i_beq:  branch_taken = a_de == b_de;
            de.i_bne:  branch_taken = a_de != b_de;
            de.i_blt:  branch_taken = $signed(a_de) < $signed(b_de);
            de.i_bge:  branch_taken = $signed(a_de) >= $signed(b_de);
            de.i_bltu: branch_taken = a_de < b_de;
            de.i_bgeu: branch_taken = a_de >= b_de;
            default:   branch_taken = 0;
        endcase
    end
    wire [31:0] target_de = jalr_de ? (a_de + {{20{inst_de[31]}}, inst_de[31:20]}) & 32'hfffffffe :
        jal_de ? pc_de +
        {{11{inst_de[31]}}, inst_de[31], inst_de[19:12], inst_de[20], inst_de[30:21], 1'b0} :
        pc_de + {{19{inst_de[31]}}, inst_de[31], inst_de[7], inst_de[30:25], inst_de[11:8], 1'b0};
    reg bad_branch_ex;
    reg [31:0] bad_target_ex;
    // 特権操作・AMO・MMIOは古いMEM/WB命令が完了してから実行し、順序を保証します。
    wire serial_ex = valid_ex &&
        (is_csr || is_mret || is_atomic || timer_mmio || mmio_access || uart_en_ex || ex.i_fencei);
    // MEMのロード結果はまだ転送できないため、実際に使うレジスタが依存する場合だけEXを保持します。
    wire load_wait = valid_ex && valid_mem && load_mem && rd_mem != 0 &&
        ((ex.uses_rs1 && rs1 == rd_mem) ||
         (ex.uses_rs2 && rs2 == rd_mem));
    // AMO/LR/SCは古い命令を完了してから、BRAMの同期読み出しを1回発行します。
    // 読み出しクロック後に旧値が保持され、その次のクロックで更新・結果確定を行います。
    reg atomic_loaded;
    wire atomic_read_enable = valid_ex && is_atomic && !is_exception && !valid_mem && !valid_wb &&
        !atomic_loaded && !reset;
    wire atomic_wait = valid_ex && is_atomic && !is_exception && !atomic_loaded;
    wire div_instruction = valid_ex && (ex.i_div || ex.i_divu || ex.i_rem || ex.i_remu);
    wire div_busy, div_done;
    wire [31:0] div_quotient, div_remainder;
    reg div_result_pending, div_result_ready;
    wire div_wait = div_instruction && !is_exception && !div_result_ready;

    mdiv divider (
        .clk(clk),
        .reset(reset),
        .start(clock_enable && div_wait && !div_busy && !div_done &&
               !div_result_pending && !reset && !load_wait),
        .signed_op(ex.i_div || ex.i_rem),
        .dividend(a),
        .divisor(b),
        .busy(div_busy),
        .done(div_done),
        .quotient(div_quotient),
        .remainder(div_remainder)
    );

    // 除算器の完了を保持し、パイプラインのクロック境界で反映します。
    always_ff @(posedge clk) begin
        if (reset) begin
            div_result_pending <= 0;
            div_result_ready <= 0;
        end else begin
            if (div_done) div_result_pending <= 1;
            if (clock_enable) begin
                if (ex_fire && div_instruction) div_result_ready <= 0;
                else if (div_result_pending) begin
                    div_result_ready <= 1;
                    div_result_pending <= 0;
                end
            end
        end
    end

    wire ex_wait = load_wait || atomic_wait || mmio_wait || div_wait ||
        ((serial_ex || is_exception) && (valid_mem || valid_wb));

    always_ff @(posedge clk) begin
        if (reset) atomic_loaded <= 0;
        else if (clock_enable) begin
            if (flush) atomic_loaded <= 0;
            else if (atomic_read_enable) atomic_loaded <= 1;
            else if (ex_fire) atomic_loaded <= 0;
        end
    end
    // ex_fireは「この立ち上がりでEXの命令を先へ進めてよい」ことを示します。
    wire ex_fire = valid_ex && !ex_wait && !reset;
    wire exception_take = is_exception && ex_fire;
    wire irq_pending = timer_pending && csr_reg.mie.mtie &&
        ((curr_cpu_mode != MACHINE_MODE) || csr_reg.mstatus.mie);
    // 割り込み保留時は新しい発行を止め、EX/MEM/WBを完了させてから進入します。
    // mepcにはまだ実行していないID命令のPCを保存します。
    wire irq_drain = irq_pending;
    wire raise_timer_interrupt = !reset && irq_pending && valid_de && !valid_ex && !valid_mem &&
        !valid_wb;
    wire fence_take = ex_fire && ex.i_fencei && !is_exception;
    // 例外・割り込み・MRET・FENCE.Iで先読みを無効化し、正しいアドレスから取り直します。
    wire flush = exception_take || raise_timer_interrupt || (ex_fire && is_mret) || fence_take;
    wire front_hold = ex_wait || serial_ex || branch_wait || (irq_drain && valid_de);
    wire id_jump = valid_de && !front_hold && (branch_taken || jal_de || jalr_de) &&
        target_de[1:0] == 0;
    // AMOはRAMを更新、LRは読み出しのみ、SCは予約が一致したときだけ書き込みます。
    wire atom_write = ex_fire && !is_exception && is_atomic && !ex.i_lr &&
        (!ex.i_sc || (reservation_valid && reservation_reg == a));
    assign uart_en = clock_enable && uart_en_ex && ex_fire && !is_exception;
    assign uart_tx_data = uart_en ? uart_data_ex : 0;

    // メモリ実体はtop.svへ配置し、CPU本体は要求と応答だけを扱います。
    assign imem_reset = reset || flush;
    assign imem_jump = id_jump;
    assign imem_stall = front_hold;
    assign imem_pc = pc;
    assign dmem_load = valid_mem && load_mem && !reset;
    assign dmem_store = valid_mem && store_mem && !reset;
    assign dmem_addr = address_mem;
    assign dmem_write_data = store_mem_data;
    assign dmem_write_mask = mask_mem;
    assign dmem_atomic_read = atomic_read_enable;
    assign dmem_atomic_write = atom_write;
    assign dmem_atomic_addr = mem_addr;
    assign dmem_atomic_data = atomic_store_data;

    always_ff @(posedge clk) begin
        if (reset) begin
            pc <= 0;
            valid_de <= 0;
            pc_de <= 0;
        end else if (clock_enable && flush) begin
            valid_de <= 0;
            if (exception_take) pc <= exception_addr;
            else if (raise_timer_interrupt) pc <= timer_int_addr;
            else if (is_mret) pc <= csr_reg.mepc;
            else pc <= pc_plus;
        end else if (clock_enable && !front_hold) begin
            pc <= id_jump ? target_de : pc + 4;
            pc_de <= pc;
            valid_de <= !id_jump;
        end
    end
    always_ff @(posedge clk) begin
        if (reset || (clock_enable && flush)) begin
            valid_ex <= 0;
            inst <= 32'h13;
            ex <= '0;
            pc_ex <= 0;
            a_ex <= 0;
            b_ex <= 0;
            bad_branch_ex <= 0;
            bad_target_ex <= 0;
        end else if (clock_enable && ex_wait) begin
            a_ex <= a;
            b_ex <= b;
        end else if (clock_enable && (serial_ex || branch_wait || irq_drain)) begin
            valid_ex <= 0;
            ex <= '0;
        end else if (clock_enable) begin
            valid_ex <= valid_de;
            inst <= inst_de;
            ex <= de;
            pc_ex <= pc_de;
            a_ex <= a_de;
            b_ex <= b_de;
            bad_target_ex <= target_de;
            bad_branch_ex <= (branch_taken || jal_de || jalr_de) && target_de[1:0] != 0;
        end
    end
    // EXで確定したCSR/AMO/SCの返却値をMEM/WBへ運び、通常命令と同じ順序で書き戻します。
    wire [31:0] special_result = is_csr ? csr_old : is_atomic ?
        (ex.i_sc ? ((reservation_valid && reservation_reg == a) ? 0 : 1) : mem_out) : write_back_data;
    always_ff @(posedge clk) begin
        if (reset) begin
            pc_mem <= 0;
            pc_wb <= 0;
            valid_mem <= 0;
            valid_wb <= 0;
            wb_mem <= 0;
            wb_wb <= 0;
            load_mem <= 0;
            store_mem <= 0;
            load_wb <= 0;
            rd_mem <= 0;
            rd_wb <= 0;
            result_mem <= 0;
            result_wb <= 0;
            address_mem <= 0;
            store_mem_data <= 0;
            mask_mem <= 0;
            read_mask_mem <= 0;
            read_mask_wb <= 0;
        end else if (clock_enable) begin
            pc_wb <= pc_mem;
            pc_mem <= pc_ex;
            valid_wb <= valid_mem;
            wb_wb <= wb_mem;
            rd_wb <= rd_mem;
            result_wb <= result_mem;
            load_wb <= load_mem;
            read_mask_wb <= read_mask_mem;
            valid_mem <= ex_fire && !is_exception;
            wb_mem <= ex_fire && !is_exception && (is_write_back || is_csr || is_atomic);
            rd_mem <= rd;
            result_mem <= special_result;
            load_mem <= ex_fire && is_load && !timer_mmio && !mmio_access && !is_exception;
            store_mem <= ex_fire && is_store && !timer_mmio && !mmio_access && !is_exception;
            address_mem <= mem_addr;
            store_mem_data <= store_data;
            mask_mem <= wmem;
            read_mask_mem <= rmem;
        end
    end
    always_ff @(posedge clk) begin
        if (!reset && clock_enable && valid_wb && wb_wb && rd_wb != 0) regfile[rd_wb] <= wb_result;
    end

    // EX段では、保持した命令からレジスタ番号と即値を取り出します。
    wire [4:0] rd = inst[11:7];
    wire [4:0] rs1 = inst[19:15];
    wire [4:0] rs2 = inst[24:20];
    wire [4:0] shamt = inst[24:20];
    wire sign = inst[31];

    wire [31:0] broffset = {{19{sign}}, inst[31], inst[7], inst[30:25], inst[11:8], 1'b0};
    wire [31:0] simm = {{20{sign}}, inst[31:20]};
    wire [31:0] stimm = {{20{sign}}, inst[31:25], inst[11:7]};
    wire [31:0] uimm = {inst[31:12], 12'h0};
    wire [31:0] jaloffset = {{11{sign}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0};
    wire [11:0] csr = inst[31:20];
    wire [31:0] zimm = {27'h0, inst[19:15]};

    reg [31:0] regfile[1:31];  // regfile[0] is zero register.
    wire [31:0] a = rs1 == 0 ? 0 : valid_mem && wb_mem && !load_mem && rd_mem == rs1 ? result_mem :
        valid_wb && wb_wb && rd_wb == rs1 ? wb_result :
        a_ex;  // index 0 is zero register, so return 0.
    wire [31:0] b = rs2 == 0 ? 0 : valid_mem && wb_mem && !load_mem && rd_mem == rs2 ? result_mem :
        valid_wb && wb_wb && rd_wb == rs2 ? wb_result :
        b_ex;  // index 0 is zero register, so return 0.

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
    wire [31:0] mmio_window = alu_out & AXI_MMIO_MASK;
    wire external_mmio = AXI_MMIO &&
        (mmio_window == UART_MMIO_BASE || mmio_window == SPI_MMIO_BASE);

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
        uart_en_ex     = 0;
        uart_data_ex   = 0;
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
            //end else
            //if(raise_timer_interrupt)begin
            //  is_store = 0;
            //  is_csr = 0;
            //  is_atomic = 0;
            //  is_write_back = 0;
        end else begin
            case (1'b1)
                ex.i_add: begin
                    alu_out = a + b;
                    is_write_back = 1;
                end

                ex.i_sub: begin
                    alu_out = a - b;
                    is_write_back = 1;
                end

                ex.i_and: begin
                    alu_out = a & b;
                    is_write_back = 1;
                end

                ex.i_or: begin
                    alu_out = a | b;
                    is_write_back = 1;
                end

                ex.i_xor: begin
                    alu_out = a ^ b;
                    is_write_back = 1;
                end

                ex.i_sll: begin
                    alu_out = a << b[4:0];
                    is_write_back = 1;
                end

                ex.i_srl: begin
                    alu_out = a >> b[4:0];
                    is_write_back = 1;
                end

                ex.i_sra: begin
                    alu_out = $signed(a) >>> b[4:0];
                    is_write_back = 1;
                end

                ex.i_slli: begin
                    alu_out = a << shamt;
                    is_write_back = 1;
                end

                ex.i_srli: begin
                    alu_out = a >> shamt;
                    is_write_back = 1;
                end

                ex.i_srai: begin
                    alu_out = $signed(a) >>> shamt;
                    is_write_back = 1;
                end

                ex.i_slt: begin
                    if ($signed(a) < $signed(b)) alu_out = 1;
                    is_write_back = 1;
                end

                ex.i_sltu: begin
                    if ({1'b0, a} < {1'b0, b}) alu_out = 1;
                    is_write_back = 1;
                end

                ex.i_addi: begin
                    alu_out = a + simm;
                    is_write_back = 1;
                end

                ex.i_andi: begin
                    alu_out = a & simm;
                    is_write_back = 1;
                end

                ex.i_ori: begin
                    alu_out = a | simm;
                    is_write_back = 1;
                end

                ex.i_xori: begin
                    alu_out = a ^ simm;
                    is_write_back = 1;
                end

                ex.i_slti: begin
                    if ($signed(a) < $signed(simm)) alu_out = 1;
                    is_write_back = 1;
                end

                ex.i_sltiu: begin
                    if ({1'b0, a} < {1'b0, simm}) alu_out = 1;
                    is_write_back = 1;
                end

                ex.i_lw: begin  // load 4bytes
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

                ex.i_lbu: begin  // load 1byte unsigned
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = 5'b00001 << alu_out[1:0];
                    is_write_back = 1;
                    is_load = 1;
                end

                ex.i_lb: begin  // load 1byte
                    alu_out = a + simm;
                    mem_addr = {2'b0, alu_out[31:2]};
                    rmem = (5'b00001 << alu_out[1:0]) | 5'b10000;
                    is_write_back = 1;
                    is_load = 1;
                end

                ex.i_lhu: begin  // load 2bytes unsigned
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

                ex.i_lh: begin  // load 2bytes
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

                ex.i_sb: begin  // 1 byte store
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
                        uart_en_ex = 1;
                        uart_data_ex = store_data[7:0];
                    end
                end

                ex.i_sh: begin  // 2 bytes store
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

                ex.i_sw: begin  // 4バイトのワード読み出し store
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

                ex.i_beq: begin
                    if (a == b) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                ex.i_bne: begin
                    if (a != b) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                ex.i_blt: begin
                    if ($signed(a) < $signed(b)) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                ex.i_bge: begin
                    if ($signed(a) >= $signed(b)) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                ex.i_bltu: begin
                    if ({1'b0, a} < {1'b0, b}) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                ex.i_bgeu: begin
                    if ({1'b0, a} >= {1'b0, b}) begin
                        alu_out   = 1;
                        is_jump   = 1;
                        jump_addr = pc_ex + broffset;
                    end
                end

                ex.i_auipc: begin
                    alu_out = pc_ex + uimm;
                    is_write_back = 1;
                end

                ex.i_lui: begin
                    alu_out = uimm;
                    is_write_back = 1;
                end

                ex.i_jal: begin
                    alu_out       = pc_plus;  // set pc+4 to link register
                    is_write_back = 1;
                    jump_addr     = pc_ex + jaloffset;
                    is_jump       = 1;
                end
                ex.i_jalr: begin
                    alu_out       = pc_plus;  // set pc+4 to link register
                    is_write_back = 1;
                    jump_addr     = (a + simm) & 32'hfffffffe;
                    is_jump       = 1;
                end

                ex.i_mul: begin
                    mul = $signed(a) * $signed(b);
                    alu_out = mul[31:0];
                    is_write_back = 1;
                end

                ex.i_mulh: begin
                    mul = $signed({{32{a[31]}}, a}) * $signed({{32{b[31]}}, b});
                    alu_out = mul[63:32];
                    is_write_back = 1;
                end

                ex.i_mulhsu: begin
                    mul = $signed({{32{a[31]}}, a}) * $signed({32'b0, b});
                    alu_out = mul[63:32];
                    is_write_back = 1;
                end

                ex.i_mulhu: begin
                    mul = a * b;
                    alu_out = mul[63:32];
                    is_write_back = 1;
                end

                ex.i_div, ex.i_divu, ex.i_rem, ex.i_remu: begin
                    alu_out = (ex.i_rem || ex.i_remu) ? div_remainder : div_quotient;
                    is_write_back = div_result_ready;
                end

                ex.i_csrrw, ex.i_csrrs, ex.i_csrrc, ex.i_csrrwi, ex.i_csrrsi, ex.i_csrrci: begin
                    is_csr = 1;
                    if (curr_cpu_mode != MACHINE_MODE || !csr_supported(csr)) begin
                        is_csr = 0;
                        is_exception = 1;
                        exception_code = (ex_order(ILLEGAL_INSTRUCTION) > ex_order(exception_code))
                            ? ILLEGAL_INSTRUCTION : exception_code;
                    end
                end

                ex.i_mret: begin
                    if (curr_cpu_mode == MACHINE_MODE) is_mret = 1;
                    else begin
                        is_exception   = 1;
                        exception_code = ILLEGAL_INSTRUCTION;
                    end
                end

                ex.i_amoadd, ex.i_amoand, ex.i_amomax, ex.i_amomaxu, ex.i_amomin, ex.i_amominu, ex.i_amomor, ex.i_amoswap,
                    ex.i_amoxor, ex.i_sc, ex.i_lr: begin
                    is_atomic = 1;
                    mem_addr = {2'b0, a[31:2]};
                    wmem = 4'b1111;
                    if (a[1:0] != 0) begin
                        is_exception = 1;
                        exception_code = ex.i_lr ? LOAD_ADDR_MISSALIGNED : STORE_AMO_ADDR_MISSALIGN;
                        fault_value = a;
                    end

                end

                ex.i_ecall: begin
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

                ex.i_ebreak: begin
                    is_exception = 1;
                    exception_code = (ex_order(BREAKPOINT) > ex_order(exception_code)) ?
                        BREAKPOINT : exception_code;
                end

                ex.i_fence, ex.i_fencei: begin
                end
                default: begin
                    is_exception   = 1;
                    exception_code = ILLEGAL_INSTRUCTION;
                end
            endcase
        end

        if (!is_exception && (is_load || is_store) && !timer_mmio && !external_mmio &&
            alu_out >= DATA_BYTE_END && !(alu_out >= DDR_BASE && alu_out < DDR_END)) begin
            is_exception = 1;
            exception_code = is_store ? STORE_AMO_ACCESS_FAULT : LOAD_ACCESS_FAULT;
            fault_value = alu_out;
        end
        if (!is_exception && (is_load || is_store) && timer_mmio &&
            (curr_cpu_mode != MACHINE_MODE || !(ex.i_lw || ex.i_sw))) begin
            is_exception = 1;
            exception_code = is_store ? STORE_AMO_ACCESS_FAULT : LOAD_ACCESS_FAULT;
            fault_value = alu_out;
        end
        if (!is_exception && is_atomic && a >= DATA_BYTE_END && !(a >= DDR_BASE && a < DDR_END)) begin
            is_exception = 1;
            exception_code = ex.i_lr ? LOAD_ACCESS_FAULT : STORE_AMO_ACCESS_FAULT;
            fault_value = a;
        end
        if (!is_exception && is_jump && jump_addr[1:0] != 0) begin
            is_exception = 1;
            exception_code = INSTRUCTION_ADDR_MISSALIGN;
            fault_value = jump_addr;
        end
        if ((pc_ex >= INST_BYTE_END && !(pc_ex >= DDR_BASE && pc_ex < DDR_END)) ||
            pc_ex[1:0] != 0) begin
            is_exception = 1;
            exception_code = (pc_ex[1:0] != 0) ? INSTRUCTION_ADDR_MISSALIGN :
                INSTRUCTION_ACCESS_FAULT;
            fault_value = pc_ex;
        end
        if (is_exception &&
            (exception_code == LOAD_ADDR_MISSALIGNED || exception_code == STORE_AMO_ADDR_MISSALIGN))
            fault_value = is_atomic ? a : alu_out;
        if (bad_branch_ex && valid_ex) begin
            is_exception = 1;
            exception_code = INSTRUCTION_ADDR_MISSALIGN;
            fault_value = bad_target_ex;
        end
        mmio_access = !reset && valid_ex && !is_exception &&
                      (is_load || is_store) && !timer_mmio && external_mmio;
        if (mmio_access && !valid_mem && !valid_wb && mmio_ready && mmio_error) begin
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
            uart_en_ex = 0;
            uart_data_ex = 0;
        end
    end

    // AMOの更新値を選択します。アドレス・アクセス制御と分け、読み出しデータとの循環を避けます。
    // rdへ返すのはこの更新値ではなく、更新前のmem_outです。
    reg [31:0] atomic_store_data;
    always_comb begin
        case (1'b1)
            ex.i_amoadd:  atomic_store_data = mem_out + b;
            ex.i_amoand:  atomic_store_data = mem_out & b;
            ex.i_amomax:  atomic_store_data = ($signed(mem_out) > $signed(b)) ? mem_out : b;
            ex.i_amomaxu: atomic_store_data = (mem_out > b) ? mem_out : b;
            ex.i_amomin:  atomic_store_data = ($signed(mem_out) < $signed(b)) ? mem_out : b;
            ex.i_amominu: atomic_store_data = (mem_out < b) ? mem_out : b;
            ex.i_amomor:  atomic_store_data = mem_out | b;
            ex.i_amoxor:  atomic_store_data = mem_out ^ b;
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
        end else if (clock_enable) begin
            mtime <= mtime + 1;
            if (is_store && ex_fire && !is_exception) begin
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
    wire csr_read_enable = is_csr && !((ex.i_csrrw || ex.i_csrrwi) && rd == 0);
    // CSRRS/CSRRCはrs1=x0、即値版は即値0なら書き込み自体を抑止します。
    wire csr_write_enable = is_csr &&
        (ex.i_csrrw || ex.i_csrrwi || ((ex.i_csrrs || ex.i_csrrc || ex.i_csrrsi || ex.i_csrrci) && rs1 != 0));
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
            ex.i_csrrw:  csr_new = a;
            ex.i_csrrs:  csr_new = csr_old | a;
            ex.i_csrrc:  csr_new = csr_old & ~a;
            ex.i_csrrwi: csr_new = zimm;
            ex.i_csrrsi: csr_new = csr_old | zimm;
            ex.i_csrrci: csr_new = csr_old & ~zimm;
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
        end else if (clock_enable && exception_take) begin
            curr_cpu_mode                 <= MACHINE_MODE;
            csr_reg.mstatus.mpp           <= curr_cpu_mode;
            csr_reg.mstatus.mie           <= 0;  // interrupt is not supported when exception.
            csr_reg.mstatus.mpie          <= csr_reg.mstatus.mie;
            csr_reg.mcause.interrupt      <= 0;
            csr_reg.mepc                  <= pc_ex;
            csr_reg.mtval                 <= fault_value;
            csr_reg.mcause.exception_code <= exception_code;
        end else if (clock_enable && raise_timer_interrupt) begin
            curr_cpu_mode                 <= MACHINE_MODE;
            csr_reg.mstatus.mpp           <= curr_cpu_mode;
            csr_reg.mstatus.mie           <= 0;  // nested interrupt is not supported.
            csr_reg.mstatus.mpie          <= csr_reg.mstatus.mie;
            csr_reg.mcause.interrupt      <= 1;
            csr_reg.mcause.exception_code <= MACHINE_TIMER_INTERRUPT;
            csr_reg.mepc                  <= pc_de;
        end else if (clock_enable && is_mret && ex_fire) begin
            curr_cpu_mode        <= csr_reg.mstatus.mpp;
            csr_reg.mstatus.mie  <= csr_reg.mstatus.mpie;
            csr_reg.mstatus.mpie <= 1;  // enable insterrupt again
            // 復帰後のMPPは最下位の実装モードへ戻します。mepc/mcauseはここでは消しません。
            csr_reg.mstatus.mpp  <= USER_MODE;

        end else if (clock_enable && csr_write_enable && ex_fire) begin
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
            else if (mmio_access) write_back_data = extend_load(mmio_rdata, rmem);
            else write_back_data = load_data;
        end else write_back_data = alu_out;
    end

    // 予約の更新は実行を許可した命令だけで行います。AMO実行前には古いMEM/WB命令を完了させます。
    always_ff @(posedge clk) begin
        if (reset) begin
            reservation_reg   <= 0;
            reservation_valid <= 0;
        end else if (clock_enable && ex_fire && !is_exception) begin
            if (is_store || (is_atomic && !ex.i_lr)) reservation_valid <= 0;
            if (is_atomic && ex.i_lr) begin
                reservation_reg   <= a;
                reservation_valid <= 1;
            end
        end
    end
endmodule
