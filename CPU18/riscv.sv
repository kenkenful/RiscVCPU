`default_nettype none

`include "define.sv"

module riscv #(
    // 1ならUARTとSPIをAXI経由でアクセスする。DDRはこの設定に関わらずAXIを使う。
    parameter AXI_MMIO = 1'b0
)(
      clk,
      reset,
      uart_irq,
      uart_en,
      uart_tx_data,
      ddr_fault,
      cache_invalidate,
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

    input wire clk;             // CPUクロック
    input wire reset;           // High有効の同期リセット
    input wire uart_irq;        // AXI UART Liteと同じクロックの割り込み入力
    // 直接UART用の送信パルスと送信バイト。AXI UARTへの要求はmmio_*を使う。
    output reg uart_en;
    output reg [7:0] uart_tx_data;
    // DDRのAXIエラーで1になり、リセットまでCPUを停止する。
    output reg ddr_fault;
    output wire cache_invalidate; // FENCE.IでDDRキャッシュの有効ビットを消去する。
    // AXI自体は外部ラッパーで処理します。応答まで現在の命令を保持します。
    // validは要求有効、writeは書き込み（0なら読み出し）。addrは4バイト境界にそろえる。
    // wdataはバイト位置を調整済みの書き込み値、wstrbは書き込むバイトごとの許可信号。
    // readyはAXI応答の到着を示す。正常な読み出しではrdataが有効で、異常時はerrorも立つ。
    output wire mmio_valid, mmio_write;
    output wire [31:0] mmio_addr, mmio_wdata;
    output wire [3:0] mmio_wstrb;
    input wire mmio_ready, mmio_error;
    input wire [31:0] mmio_rdata;
    // BRAMの同期ポート。addrはバイトアドレスを4で割ったワード番号。
    // en有効時、wstrbが0なら読み出し、1のビットがあれば対応するバイトを書き込む。
    // ram_readはBRAMが読み出しクロック端の後に出力する32ビット値。
    output wire ram_en;
    output wire [11:0] ram_addr;
    output wire [31:0] ram_wdata;
    output wire [3:0] ram_wstrb;
    input wire [31:0] ram_read;

    // 1命令ずつ処理する。FETCHでBRAMを読み、DDRならFETCH_DDRでAXI応答を待つ。
    // DECODEで命令とオペランドを保持し、EXECUTEで演算・アドレス計算を行う。
    // MEMORYでロード・ストアを処理し、AMOでは読み出し後にAMO_WRITEで更新する。
    // WRITEBACKでレジスタに結果を書き、PCを次の命令へ進める。
    typedef enum logic [2:0] {
        FETCH, FETCH_DDR, DECODE, EXECUTE, MEMORY, AMO_WRITE, WRITEBACK
    } state_t;
    state_t state;

    // 命令フェッチとデータアクセスは16 KiBの同期BRAMの単一ポートを共有する。
    localparam addr_width = inst_addr_width;

    // pcは処理中の命令のバイトアドレス。instructionはDECODEで保持した命令語。
    // fetch_wordはDDRから取得した命令語。aとbはそれぞれrs1とrs2から読んだ値。
    // jump_addrは分岐先、is_jumpは分岐・ジャンプが成立したことを示す。
    reg [31:0] pc;
    reg [31:0] instruction, fetch_word, a, b;
    reg [31:0] jump_addr;
    reg is_jump;
    wire [31:0] pc_plus = pc + 4;
    wire [31:0] next_pc = is_jump ? jump_addr : pc_plus;
    function automatic in_ddr(input [31:0] address);
        in_ddr = address >= DDR_BASE && address < DDR_END;
    endfunction
    // PCがBRAM内なら同期読み出し値を使い、DDRなら先に保持したfetch_wordを使う。
    // instはデコード対象の命令語。DECODE以降はinstructionを使って命令を固定する。
    wire fetch_bram = pc[31:addr_width+2] == 0;
    wire [31:0] inst = (state == DECODE)
        ? (fetch_bram ? ram_read : fetch_word) : instruction;
    wire active = !reset && !ddr_fault; // CPUが状態更新やメモリアクセスを行える条件

    // 命令語から命令種別、レジスタ番号、即値を取り出す。
    wire [6:0] opcode = inst[6:0];
    wire [2:0] funct3  = inst[14:12];
    wire [6:0] funct7  = inst[31:25];
    wire [4:0] rd     = inst[11:7];
    wire [4:0] rs1     = inst[19:15];
    wire [4:0] rs2     = inst[24:20];
    wire [4:0] shamt  = inst[24:20];
    wire sign   = inst[31];
    wire [11:0] imm    = inst[31:20];

    // broffsetとjaloffsetはPC相対変位。simmはI形式、stimmはS形式の符号付き即値。
    // uimmはLUIとAUIPCが使う上位即値。i_*は名前に対応する命令のデコード結果。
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

    wire i_mret = inst == 32'h30200073;
    wire i_wfi = inst == WFI_INSTRUCTION;
    wire i_csr = i_csrrw || i_csrrs || i_csrrc || i_csrrwi || i_csrrsi || i_csrrci;
    wire [11:0] csr = imm;
    // CSRRS/CSRRCはrs1またはuimmが0なら読み取りのみ。
    wire csr_write_enable = i_csr && (i_csrrw || i_csrrwi || rs1 != 0);
    wire csr_read_only = csr[11:10] == 2'b11;
    wire i_amoadd  = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b00000);
    wire i_amoand  = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b01100);
    wire i_amomax  = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b10100);
    wire i_amomaxu = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b11100);
    wire i_amomin  = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b10000);
    wire i_amominu = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b11000);
    wire i_amomor  = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b01000);
    wire i_amoswap = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b00001);
    wire i_amoxor  = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b00100);
    wire i_sc      = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b00011);
    wire i_lr      = (opcode == 7'b0101111) & (funct3 == 3'b010) & (inst[31:27] == 5'b00010) & (rs2 == 0);
    // amoは読み出し→演算→書き込みを行う命令。atomic_opにはLRとSCも含める。
    // LRで読んだアドレスをreservation_regに記録し、reservation_validで予約の有効性を保持する。
    // SCは有効な予約とアドレスが一致した場合だけ書き込む。sc_okがその判定結果。
    wire amo = i_amoadd || i_amoand || i_amomax || i_amomaxu || i_amomin ||
               i_amominu || i_amomor || i_amoswap || i_amoxor;
    wire atomic_op = amo || i_lr || i_sc;
    reg reservation_valid;
    reg [31:0] reservation_reg;
    wire sc_ok = reservation_valid && reservation_reg == a;

    // csr_regはマシンモード用CSRの集合。curr_cpu_modeは現在の特権モード。
    // mtimeは64ビットの時刻カウンタ、mtimecmpは割り込みを保留にするしきい値。
    // timer_pendingは比較結果、timer_irqは現在のモードと割り込み許可を加味した要求。
    csr_reg_t csr_reg;
    reg [1:0] curr_cpu_mode;
    reg msip;
    reg [63:0] mtime, mtimecmp;
    wire timer_pending = mtime >= mtimecmp;
    reg uart_irq_q, uart_pending;
    wire uart_irq_edge = uart_irq && !uart_irq_q;
    wire interrupts_enabled = curr_cpu_mode != MACHINE_MODE || csr_reg.mstatus.mie;
    wire timer_irq = timer_pending && csr_reg.mie.mtie && interrupts_enabled;
    wire external_irq = uart_pending && csr_reg.mie.meie && interrupts_enabled;
    wire software_irq = msip && csr_reg.mie.msie && interrupts_enabled;
    wire irq_pending = external_irq || software_irq || timer_irq;
    wire [3:0] interrupt_code = external_irq ? MACHINE_EXTERNAL_INTERRUPT :
                                software_irq ? MACHINE_SOFTWARE_INTERRUPT : 4'(MACHINE_TIMER_INTERRUPT);

    reg    [31:0] regfile [1:31];                  //  regfile[0] is zero register.

    // DIV/REM系は反復除算器を使う。div_busyは計算中、div_doneは結果が出たことを示す。
    // div_wait中はEXECUTEを維持し、完了したら商または余りを取り込む。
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

    // EXECUTEで作る組み合わせ信号。後続の状態で使う値はクロック端で保持する。
    // store_dataはストア値を対象バイト位置に移動したもの。
    // wmemは4ビットの書き込みマスク。rmemは下位4ビットが読み出すバイト位置、
    // 上位1ビットが符号拡張指定。rmemが0ならロードはない。
    reg [31:0] store_data;
    reg [3:0] wmem;
    reg [4:0] rmem;

    // mulは64ビットの積。alu_outは演算結果、またはロード・ストアの実効バイトアドレス。
    // is_load/is_storeはメモリアクセスの種別。is_write_backはrdに結果を返す命令を示す。
    reg [63:0] mul;
    reg is_load;
    reg is_store;
    reg is_write_back;
    reg [31:0] alu_out;

    // faultは実行時に検出した例外。fault_causeは原因コード、fault_valueはmtvalに入れる情報。
    // legacy_uartは直接UART出力として扱うストアを示す。
    reg fault;
    reg [3:0] fault_cause;
    reg [31:0] fault_value;
    reg legacy_uart;
    // EXECUTEの終端で保持する値。MEMORYやWRITEBACKで同じ命令の情報を使い続ける。
    // saved_next_pcは命令完了後のPC。resultは保持したalu_out。
    // saved_store_data/saved_wmem/saved_rmemは保持したメモリアクセス情報。
    // mmio_read_wordはMEMORYで保持するAXI応答データ、または内部タイマーの読み出し値。
    // saved_write_backはrdへの書き戻し要否。
    // saved_busはDDRや外部UART/SPIへAXI要求を出すデータアクセスを示す。
    // saved_uartは直接UART、saved_clintはCLINTを選ぶ。DDRの命令フェッチはfetch_ddrで判定する。
    reg [31:0] saved_next_pc, result, saved_store_data, mmio_read_word;
    reg [3:0] saved_wmem;
    reg [4:0] saved_rmem;
    reg saved_write_back, saved_bus, saved_uart, saved_clint;

    // clint_accessはCLINTのレジスタアドレス、external_mmioは外部UART/SPIの範囲を示す。
    // memory_activeはデータアクセス中、fetch_ddrはDDRからの命令フェッチ中を示す。
    // AMOの書き込みでは演算後の値と全4バイトの書き込みマスクを使う。
    wire clint_access = alu_out == CLINT_MSIP_ADDR ||
                        alu_out == CLINT_MTIME_ADDR || alu_out == CLINT_MTIME_ADDR + 4 ||
                        alu_out == CLINT_MTIMECMP_ADDR || alu_out == CLINT_MTIMECMP_ADDR + 4;
    wire external_mmio = AXI_MMIO &&
        ((alu_out & AXI_MMIO_MASK) == UART_MMIO_BASE ||
         (alu_out & AXI_MMIO_MASK) == SPI_MMIO_BASE);
    wire memory_active = active && (state == MEMORY || state == AMO_WRITE);
    wire fetch_ddr = active && state == FETCH_DDR;
    wire [3:0] memory_wstrb = state == AMO_WRITE ? 4'b1111 : saved_wmem;
    reg [31:0] atomic_store_data;
    reg [31:0] csr_old, csr_new;
    wire [31:0] memory_wdata = state == AMO_WRITE ? atomic_store_data : saved_store_data;
    assign mmio_valid = fetch_ddr || (memory_active && saved_bus);
    assign mmio_write = !fetch_ddr && |memory_wstrb;
    assign mmio_addr = fetch_ddr ? pc : {result[31:2], 2'b00};
    assign mmio_wdata = memory_wdata;
    assign mmio_wstrb = fetch_ddr ? 4'b0 : memory_wstrb;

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
        fault_value = 0;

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

            i_sw: begin                                    // 32ビットワード store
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
            i_csr, i_mret: begin
                if (curr_cpu_mode != MACHINE_MODE || (i_csr &&
                    (!csr_supported(csr) || (csr_read_only && csr_write_enable)))) begin
                    fault = 1;
                    fault_cause = 2;
                    fault_value = inst;
                end
                alu_out = csr_old;
                is_write_back = i_csr;
            end
            atomic_op: begin
                alu_out = a;
                is_load = !i_sc;
                is_store = i_sc && sc_ok;
                is_write_back = 1;
                rmem = i_sc ? 5'b0 : 5'b01111;
                wmem = is_store ? 4'b1111 : 4'b0;
                if (a[1:0] != 0 || (a[31:addr_width+2] != 0 && !in_ddr(a))) begin
                    fault = 1;
                    fault_value = a;
                    if (a[1:0] != 0) fault_cause = i_lr ? 4'd4 : 4'd6;
                    else fault_cause = i_lr ? 4'd5 : 4'd7;
                end
                if (i_sc && !sc_ok && !fault) alu_out = 1;
            end
            i_fence, i_fencei: begin end
            i_wfi: begin end // 停止せず、次の命令へ進む。
            i_ecall: begin
                fault = 1;
                fault_cause = curr_cpu_mode == MACHINE_MODE ? 4'd11 : 4'd8;
            end
            i_ebreak: begin fault = 1; fault_cause = 3; end
            default: begin fault = 1; fault_cause = 2; fault_value = inst; end
        endcase

        if (!atomic_op && (is_load || is_store)) begin
            if (((i_lh || i_lhu || i_sh) && alu_out[0]) ||
                ((i_lw || i_sw) && alu_out[1:0] != 0)) begin
                fault = 1;
                fault_cause = is_store ? 4'd6 : 4'd4;
            end else if (clint_access ? (curr_cpu_mode != MACHINE_MODE || !(i_lw || i_sw)) :
                         (alu_out[31:addr_width+2] != 0 && !external_mmio && !in_ddr(alu_out))) begin
                fault = 1;
                fault_cause = is_store ? 4'd7 : 4'd5;
            end
            if (fault) fault_value = alu_out;
        end
        if (is_jump && jump_addr[1:0] != 0) begin
            fault = 1;
            fault_cause = 0;
            fault_value = jump_addr;
        end
    end

    function automatic csr_supported(input [11:0] addr);
        case (addr)
            MSTATUS_ADDR, MISA_ADDR, MIE_ADDR, MTVEC_ADDR, MSCRATCH_ADDR, MEPC_ADDR,
                MCAUSE_ADDR, MTVAL_ADDR, MIP_ADDR, MHART_ADDR,
                PMPCFG0, PMPCFG1, PMPCFG2, PMPCFG3, PMPADDR0, PMPADDR1, PMPADDR2, PMPADDR3,
                PMPADDR4, PMPADDR5, PMPADDR6, PMPADDR7, PMPADDR8, PMPADDR9, PMPADDR10, PMPADDR11,
                PMPADDR12, PMPADDR13, PMPADDR14, PMPADDR15:
            csr_supported = 1;
            default: csr_supported = 0;
        endcase
    endfunction

    // AXIとタイマーはMEMORYで応答データを保持する。BRAMは同期読み出し出力を使う。
    wire [31:0] read_word = (saved_bus || saved_clint) ? mmio_read_word : ram_read;
    // load_dataはバイト選択・符号拡張を終えた、rdに書き戻す32ビット値。
    reg [31:0] load_data;

    always_comb begin
        case (saved_rmem)
            // 符号なしバイトをゼロ拡張
            5'b00001: load_data = {24'h0, read_word[7:0]};
            5'b00010: load_data = {24'h0, read_word[15:8]};
            5'b00100: load_data = {24'h0, read_word[23:16]};
            5'b01000: load_data = {24'h0, read_word[31:24]};
            // 符号付きバイトを符号拡張
            5'b10001: load_data = {{24{read_word[7]}}, read_word[7:0]};
            5'b10010: load_data = {{24{read_word[15]}}, read_word[15:8]};
            5'b10100: load_data = {{24{read_word[23]}}, read_word[23:16]};
            5'b11000: load_data = {{24{read_word[31]}}, read_word[31:24]};
            // 符号なしハーフワードをゼロ拡張
            5'b00011: load_data = {16'h0, read_word[15:0]};
            5'b01100: load_data = {16'h0, read_word[31:16]};
            // 符号付きハーフワードを符号拡張
            5'b10011: load_data = {{16{read_word[15]}}, read_word[15:0]};
            5'b11100: load_data = {{16{read_word[31]}}, read_word[31:16]};
            // 32ビットワード
            5'b01111: load_data = read_word;
            default: load_data = 0;
        endcase
    end


    // AMOの更新値。read_wordは更新前の値で、演算にもrdへの書き戻しにも使う。
    // AMO_WRITEではatomic_store_dataを同じアドレスに書き込む。
    always_comb begin
        case (1'b1)
            i_amoadd:  atomic_store_data = read_word + b;
            i_amoand:  atomic_store_data = read_word & b;
            i_amomax:  atomic_store_data = ($signed(read_word) > $signed(b)) ? read_word : b;
            i_amomaxu: atomic_store_data = (read_word > b) ? read_word : b;
            i_amomin:  atomic_store_data = ($signed(read_word) < $signed(b)) ? read_word : b;
            i_amominu: atomic_store_data = (read_word < b) ? read_word : b;
            i_amomor:  atomic_store_data = read_word | b;
            i_amoxor:  atomic_store_data = read_word ^ b;
            default:   atomic_store_data = b;
        endcase
    end

    // local_memoryはデータアクセス先がBRAMであることを示す。
    // ram_rdとram_wrはBRAMへの読み出し・書き込み許可。
    wire local_memory = memory_active && !saved_bus && !saved_clint && !saved_uart;
    wire ram_rd = (active && state == FETCH && !irq_pending && fetch_bram && pc[1:0] == 0) ||
                  (local_memory && state == MEMORY && |saved_rmem);
    wire ram_wr = local_memory && |memory_wstrb;
    assign ram_addr = (state == FETCH) ? pc[addr_width+1:2] : result[addr_width+1:2];
    assign ram_en = ram_rd || ram_wr;
    assign ram_wdata = memory_wdata;
    assign ram_wstrb = ram_wr ? memory_wstrb : 4'b0;
    always_comb begin
        uart_en = memory_active && saved_uart;
        uart_tx_data = uart_en ? saved_store_data[7:0] : 8'b0;
    end

    // executeは実行結果を取り込めるサイクル。除算中は0になる。
    // memory_doneはデータアクセスの完了判定。saved_busが1ならmmio_readyまで待つ。
    // DDRへのswはB応答、lwはR応答でmmio_readyが立つ。エラー時は上位の処理で停止する。
    wire execute = active && state == EXECUTE && !div_wait;
    assign cache_invalidate = execute && !fault && i_fencei;
    wire memory_done = memory_active && (!saved_bus || mmio_ready);
    // bus_faultはAXIエラー応答。DDRのエラーだけはddr_errorとしてCPUを停止する。
    // その他の例外はexception_takeで受け付け、原因と付加情報をCSRへ記録する。
    wire bus_fault = mmio_valid && mmio_ready && mmio_error;
    wire ddr_error = bus_fault && in_ddr(mmio_addr);
    wire fetch_fault = state == FETCH && !irq_pending &&
                       (pc[1:0] != 0 || (!fetch_bram && !in_ddr(pc)));
    wire exception_take = active &&
        (fetch_fault || (execute && fault) || (bus_fault && !ddr_error));
    wire [3:0] exception_code = fetch_fault ? ((pc[1:0] != 0) ? 4'd0 : 4'd1) :
        bus_fault ? (mmio_write ? 4'd7 : 4'd5) : fault_cause;
    wire [31:0] exception_value = fetch_fault ? pc : bus_fault ? result : fault_value;
    // 割り込みは命令境界（FETCH）で受け付ける。trap_vectorはmtvecのベースアドレス。
    wire interrupt_take = active && state == FETCH && irq_pending;
    wire [31:0] trap_vector = {csr_reg.mtvec.base_addr, 2'b00}; // trap_vector は、例外・割り込みのジャンプ先を求めるためのベースアドレス。CPU17では mtvec のベース部分に下位2ビットの 00 を付けて作る。

    // UARTの立ち上がりを保持し、外部割り込みを受理したときに消去する。
    always_ff @(posedge clk) begin
        if (reset) begin
            uart_irq_q <= 0;
            uart_pending <= 0;
        end else begin
            uart_irq_q <= uart_irq;
            if (uart_irq_edge)
                uart_pending <= 1;
            else if (interrupt_take && external_irq)
                uart_pending <= 0;
        end
    end

    // csr_oldは現在のCSR値、csr_newは命令で計算した更新値。
    // csr_sourceはrs1の値、または即値形式ならrs1フィールドをゼロ拡張した値。
    wire [31:0] csr_source = funct3[2] ? {27'b0, rs1} : a;
    always_comb begin
        case (csr)
            MSTATUS_ADDR: csr_old = csr_reg.mstatus;
            MISA_ADDR:    csr_old = MISA_VALUE;
            MIE_ADDR:     csr_old = csr_reg.mie;
            MTVEC_ADDR:   csr_old = csr_reg.mtvec;
            MSCRATCH_ADDR: csr_old = csr_reg.mscratch;
            MHART_ADDR:    csr_old = MHART_ID;
            MEPC_ADDR:    csr_old = csr_reg.mepc;
            MCAUSE_ADDR:  csr_old = csr_reg.mcause;
            MTVAL_ADDR:   csr_old = csr_reg.mtval;
            MIP_ADDR:     csr_old = {20'b0, uart_pending, 3'b0, timer_pending, 3'b0, msip, 3'b0};
            default:      csr_old = 0;
        endcase
        case (funct3[1:0])
            2'b01: csr_new = csr_source;
            2'b10: csr_new = csr_old | csr_source;
            default: csr_new = csr_old & ~csr_source;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            csr_reg <= '0;
            curr_cpu_mode <= MACHINE_MODE;
        end else if (exception_take || interrupt_take) begin
            csr_reg.mepc <= pc;
            csr_reg.mstatus.mpp <= curr_cpu_mode;
            csr_reg.mstatus.mpie <= csr_reg.mstatus.mie;
            csr_reg.mstatus.mie <= 0;
            curr_cpu_mode <= MACHINE_MODE;
            if (interrupt_take) csr_reg.mcause <= {1'b1, 27'b0, interrupt_code};
            else begin
                csr_reg.mcause <= {28'b0, exception_code};
                csr_reg.mtval <= exception_value;
            end
        end else if (execute && !fault && i_mret) begin
            curr_cpu_mode <= csr_reg.mstatus.mpp;
            csr_reg.mstatus.mie <= csr_reg.mstatus.mpie;
            csr_reg.mstatus.mpie <= 1;
            csr_reg.mstatus.mpp <= USER_MODE;
        end else if (execute && !fault && csr_write_enable) begin
            case (csr)
                MSTATUS_ADDR: csr_reg.mstatus <= {19'b0,
                    (csr_new[12:11] == MACHINE_MODE ? MACHINE_MODE : USER_MODE),
                    3'b0, csr_new[7], 3'b0, csr_new[3], 3'b0};
                MIE_ADDR:    csr_reg.mie <= csr_new & MACHINE_INTERRUPT_ENABLE_MASK;
                MISA_ADDR:   begin end // WARL。サポートするISAとXLENは固定。
                MTVEC_ADDR:  csr_reg.mtvec <= {csr_new[31:2], 1'b0, (csr_new[1:0] == 1)};
                MSCRATCH_ADDR: csr_reg.mscratch <= csr_new;
                MEPC_ADDR:   csr_reg.mepc <= csr_new & 32'hfffffffc;
                MCAUSE_ADDR: csr_reg.mcause <= csr_new;
                MTVAL_ADDR:  csr_reg.mtval <= csr_new;
                default: begin end // mipはハードウェアで更新し、PMPはエントリ数0。
            endcase
        end
    end

    // CLINTの各レジスタはRV32のワードアクセスで扱う。
    reg [31:0] clint_read_word;
    always_comb begin
        case (result)
            CLINT_MSIP_ADDR:        clint_read_word = {31'b0, msip};
            CLINT_MTIME_ADDR:       clint_read_word = mtime[31:0];
            CLINT_MTIME_ADDR + 4:   clint_read_word = mtime[63:32];
            CLINT_MTIMECMP_ADDR:    clint_read_word = mtimecmp[31:0];
            CLINT_MTIMECMP_ADDR + 4: clint_read_word = mtimecmp[63:32];
            default:                clint_read_word = 0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            msip <= 0;
            mtime <= 0;
            mtimecmp <= 0;
        end else if (active) begin
            mtime <= mtime + 1;
            if (memory_done && saved_clint && |saved_wmem) begin
                case (result)
                    CLINT_MSIP_ADDR:        msip <= saved_store_data[0];
                    CLINT_MTIME_ADDR:       mtime <= {mtime[63:32], saved_store_data};
                    CLINT_MTIME_ADDR + 4:   mtime <= {saved_store_data, mtime[31:0]};
                    CLINT_MTIMECMP_ADDR:    mtimecmp[31:0] <= saved_store_data;
                    CLINT_MTIMECMP_ADDR+4:  mtimecmp[63:32] <= saved_store_data;
                    default: begin end
                endcase
            end
        end
    end

    // 命令の状態遷移。DDRエラーと例外・割り込みの処理を通常の状態遷移より優先する。
    always_ff @(posedge clk) begin
        if (reset) begin
            state <= FETCH;
            pc <= 0;
            ddr_fault <= 0;
            reservation_valid <= 0;
        end else if (active) begin
            if (ddr_error) begin
                ddr_fault <= 1;
            end else if (exception_take || interrupt_take) begin // 割り込みや例外を受理したクロックで、pc をハンドラのアドレスに更新し、state を FETCH に
                pc <= trap_vector + ((interrupt_take && csr_reg.mtvec.mode == 1) ? {26'b0, interrupt_code, 2'b00} : 32'd0);
                state <= FETCH;
            end else begin
                case (state)
                    FETCH: state <= fetch_bram ? DECODE : FETCH_DDR;
                    FETCH_DDR: if (mmio_ready) begin
                        fetch_word <= mmio_rdata;
                        state <= DECODE;
                    end
                    DECODE: begin
                        instruction <= inst;
                        a <= rs1 == 0 ? 32'b0 : regfile[rs1];
                        b <= rs2 == 0 ? 32'b0 : regfile[rs2];
                        state <= EXECUTE;
                    end
                    EXECUTE: if (!div_wait) begin
                        // 演算の完了時に、次の状態で使う結果と制御情報を保持する。
                        result <= alu_out;
                        saved_next_pc <= i_mret ? csr_reg.mepc : next_pc;
                        saved_store_data <= store_data;
                        saved_wmem <= wmem;
                        saved_rmem <= rmem;
                        saved_write_back <= is_write_back;
                        saved_bus <= in_ddr(alu_out) || (external_mmio && !clint_access);
                        saved_clint <= clint_access && !atomic_op;
                        saved_uart <= legacy_uart;
                        if (i_sc || is_store || legacy_uart || amo) reservation_valid <= 0;
                        state <= (is_load || is_store || legacy_uart) ? MEMORY : WRITEBACK;
                    end
                    MEMORY: if (memory_done) begin
                        // AXIロードの応答をここで取り込み、次のWRITEBACKでrdに反映する。
                        // 通常のストアは書き戻しがないので、このクロック端でPCを進める。
                        if (saved_bus) mmio_read_word <= mmio_rdata;
                        else if (saved_clint) mmio_read_word <= clint_read_word;
                        if (amo) state <= AMO_WRITE;
                        else if (saved_write_back) state <= WRITEBACK;
                        else begin
                            pc <= saved_next_pc;
                            state <= FETCH;
                        end
                    end
                    // 更新値の書き込みが終わってから、読み出しておいた更新前の値をrdに返す。
                    AMO_WRITE: if (memory_done) state <= WRITEBACK;
                    WRITEBACK: begin
                        if (i_lr) begin
                            reservation_valid <= 1;
                            reservation_reg <= result;
                        end
                        if (saved_write_back && rd != 0)
                            regfile[rd] <= (|saved_rmem) ? load_data :
                                           (i_sc && |saved_wmem) ? 32'b0 : result;
                        pc <= saved_next_pc;
                        state <= FETCH;
                    end
                    default: state <= FETCH;
                endcase
            end
        end
    end
endmodule
