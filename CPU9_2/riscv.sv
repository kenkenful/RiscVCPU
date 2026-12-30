`default_nettype none
`include "define.sv"

module riscv #(
    parameter AXI_MMIO = 1'b0
)(
    clk,
    reset,
    uart_en,
    uart_tx_data,
    trap,
    trap_cause,
    imem_reset,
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
    output wire imem_jump;
    output wire imem_stall;
    output wire [31:0] imem_pc;
    input wire [31:0] imem_inst;
    // EXのMMIO要求は応答まで保持し、RAM側には発行しません。
    reg mmio_access;
    wire mmio_wait = mmio_access && !mmio_ready;
    wire div_instruction = valid_ex && (ex.i_div || ex.i_divu || ex.i_rem || ex.i_remu);
    wire div_busy, div_done;
    wire [31:0] div_quotient, div_remainder;
    wire div_wait = div_instruction && !div_done;
    wire execute_wait = mmio_wait || div_wait;

    mdiv divider (
        .clk(clk),
        .reset(reset),
        .start(div_wait && !div_busy && !reset && !fault && !stopping && !is_stoll),
        .signed_op(ex.i_div || ex.i_rem),
        .dividend(a),
        .divisor(b),
        .busy(div_busy),
        .done(div_done),
        .quotient(div_quotient),
        .remainder(div_remainder)
    );

    assign mmio_valid = mmio_access;
    assign mmio_write = ex.i_sb || ex.i_sh || ex.i_sw;
    assign mmio_addr = {alu_out_ex[31:2], 2'b00};
    assign mmio_wdata = store_data_ex;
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


    input wire clk;             // clock 
    input wire reset;           // reset
    output reg uart_en;
    output reg [7:0] uart_tx_data;
    output reg trap;
    output reg [3:0] trap_cause;
    reg valid_de, valid_ex;
    reg fault;
    reg [3:0] fault_cause;
    reg [1:0] drain;
    wire stopping = trap || (drain != 0);
    reg branch_bad_ex;
    reg branch_bad_de;
    wire fence_redirect = valid_ex && ex.i_fencei && !is_stoll && !stopping;

    
    reg [31:0] pc;        
    reg [31:0] jump_addr;
    reg  is_jump;
    reg  is_stoll;
          
    wire [31:0] pc_plus = pc + 4;
    wire [31:0] next_pc = (is_jump) ? jump_addr : pc_plus ;
    
    // Drain older MEM/WB instructions before reporting a halted fault.
    always_ff @(posedge clk) begin
        if (reset) begin pc <= 0; trap <= 0; trap_cause <= 0; drain <= 0; end
        else if (drain != 0) begin
            drain <= drain - 1;
            if (drain == 1) trap <= 1;
        end else if (!trap) begin
            if (fault) begin pc <= pc_ex; trap_cause <= fault_cause; drain <= 2; end
            else if (!execute_wait && (fence_redirect || !(is_stoll || is_stoll_j))) pc <= next_pc;
        end
    end

    // fetch 
    // メモリ本体はtop.svで生成し、ここでは要求・応答だけを接続します。
    assign imem_reset = reset;
    assign imem_jump = is_jump;
    assign imem_stall = execute_wait || ((is_stoll || is_stoll_j) && !fence_redirect);
    assign imem_pc = pc;
    assign inst = imem_inst;
    assign dmem_store = is_store_mem && !reset && !trap;
    assign dmem_load = is_load_mem && !mmio_load_mem && !reset && !trap;
    assign dmem_addr = mem_addr_mem;
    assign dmem_write_mask = wmem_mem;
    assign dmem_write_data = store_data_mem;
    assign load_data_mem = mmio_load_wb ? mmio_word_wb : dmem_read_data;

    // FETCH/DECODE metadata and validity follow the instruction register.
    always_ff @(posedge clk) begin
        if (reset || stopping || fault) begin
            valid_de <= 0; pc_de <= 0; pc_plus_de <= 0;
        end else if (!execute_wait && (fence_redirect || !(is_stoll || is_stoll_j))) begin
            valid_de <= !is_jump;
            pc_de <= is_jump ? 0 : pc;
            pc_plus_de <= is_jump ? 0 : pc_plus;
        end
    end

    reg [31:0] inst;
    reg [31:0] pc_de;
    reg [31:0] pc_plus_de;

    // DECODE STAGE
    de_ex_pipeline_reg de;

    reg [31:0] a_de;
    reg [31:0] b_de;
    reg [31:0] jaloffset_de;
    reg [31:0] broffset_de;
    reg [4:0]  shamt_de; 
    reg [31:0] simm_de;
    reg [31:0] uimm_de; 
    reg [31:0] stimm_de; 
    reg [4:0]  rd_de;
    reg [4:0]  rs1_de;
    reg [4:0]  rs2_de;

    reg [6:0] opcode;
    reg [2:0] funct3;
    reg [6:0] funct7; 
    reg sign;        
    reg [11:0] imm;  

    reg  [31:0] regfile [1:31];                          //  regfile[0] is zero register.

    reg [31:0] a_j;   // for jump
    reg [31:0] b_j;   // for jump
    reg is_stoll_j;  // for jump
    reg is_write_back_de;
    reg [31:0] alu_out_de;       

    reg j_uses_rs1;
    reg j_uses_rs2;

    always_comb begin
      de = '0;
      opcode    = inst[6:0];  
      funct3    = inst[14:12];
      funct7    = inst[31:25];
      sign      = inst[31];
      imm       = inst[31:20];
      
      rs1_de       = inst[19:15];
      rs2_de       = inst[24:20];
      rd_de        = inst[11:7];
      broffset_de  = {{19{sign}}, inst[31], inst[7], inst[30:25], inst[11:8], 1'b0};
      simm_de      = {{20{sign}}, inst[31:20]};                                   
      stimm_de     = {{20{sign}}, inst[31:25], inst[11:7]};                        
      uimm_de      = {inst[31:12],12'h0};                                          
      shamt_de     = inst[24:20]; 
      jaloffset_de = {{11{sign}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0}; // jal

      is_jump          = 0;
      jump_addr        = 0;
      is_write_back_de = 0; 
      alu_out_de       = 0;       

      j_uses_rs1 = 0;
      j_uses_rs2 = 0;

      // forwarding 
      a_de = (rs1_de == 0) ? 0 : (is_write_back_wb & (rd_wb == rs1_de)) ? write_back_data : regfile[rs1_de]; 
      b_de = (rs2_de == 0) ? 0 : (is_write_back_wb & (rd_wb == rs2_de)) ? write_back_data : regfile[rs2_de];  

      de.i_auipc  = (opcode == 7'b0010111);
      de.i_lui    = (opcode == 7'b0110111);
      de.i_jal    = (opcode == 7'b1101111);
      de.i_jalr   = (opcode == 7'b1100111) & (funct3 == 3'b000);
      de.i_beq    = (opcode == 7'b1100011) & (funct3 == 3'b000);
      de.i_bne    = (opcode == 7'b1100011) & (funct3 == 3'b001);
      de.i_blt    = (opcode == 7'b1100011) & (funct3 == 3'b100);
      de.i_bge    = (opcode == 7'b1100011) & (funct3 == 3'b101);
      de.i_bltu   = (opcode == 7'b1100011) & (funct3 == 3'b110);
      de.i_bgeu   = (opcode == 7'b1100011) & (funct3 == 3'b111);
      de.i_lb     = (opcode == 7'b0000011) & (funct3 == 3'b000);
      de.i_lh     = (opcode == 7'b0000011) & (funct3 == 3'b001);
      de.i_lw     = (opcode == 7'b0000011) & (funct3 == 3'b010);
      de.i_lbu    = (opcode == 7'b0000011) & (funct3 == 3'b100);
      de.i_lhu    = (opcode == 7'b0000011) & (funct3 == 3'b101);
      de.i_sb     = (opcode == 7'b0100011) & (funct3 == 3'b000);
      de.i_sh     = (opcode == 7'b0100011) & (funct3 == 3'b001);
      de.i_sw     = (opcode == 7'b0100011) & (funct3 == 3'b010);
      de.i_addi   = (opcode == 7'b0010011) & (funct3 == 3'b000);
      de.i_slti   = (opcode == 7'b0010011) & (funct3 == 3'b010);
      de.i_sltiu  = (opcode == 7'b0010011) & (funct3 == 3'b011);
      de.i_xori   = (opcode == 7'b0010011) & (funct3 == 3'b100);
      de.i_ori    = (opcode == 7'b0010011) & (funct3 == 3'b110);
      de.i_andi   = (opcode == 7'b0010011) & (funct3 == 3'b111);
      de.i_slli   = (opcode == 7'b0010011) & (funct3 == 3'b001) & (funct7 == 7'b0000000);
      de.i_srli   = (opcode == 7'b0010011) & (funct3 == 3'b101) & (funct7 == 7'b0000000);
      de.i_srai   = (opcode == 7'b0010011) & (funct3 == 3'b101) & (funct7 == 7'b0100000);
      de.i_add    = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0000000);
      de.i_sub    = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0100000);
      de.i_sll    = (opcode == 7'b0110011) & (funct3 == 3'b001) & (funct7 == 7'b0000000);
      de.i_slt    = (opcode == 7'b0110011) & (funct3 == 3'b010) & (funct7 == 7'b0000000);
      de.i_sltu   = (opcode == 7'b0110011) & (funct3 == 3'b011) & (funct7 == 7'b0000000);
      de.i_xor    = (opcode == 7'b0110011) & (funct3 == 3'b100) & (funct7 == 7'b0000000);
      de.i_srl    = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0000000);
      de.i_sra    = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0100000);
      de.i_or     = (opcode == 7'b0110011) & (funct3 == 3'b110) & (funct7 == 7'b0000000);
      de.i_and    = (opcode == 7'b0110011) & (funct3 == 3'b111) & (funct7 == 7'b0000000);
      de.i_fence  = (opcode == 7'b0001111) & (rd_de == 5'b00000) & (funct3 == 3'b000) & (rs1_de == 5'b00000) & (inst[31:28] == 4'b0000);
      de.i_fencei = (opcode == 7'b0001111) & (rd_de == 5'b00000) & (funct3 == 3'b001) & (rs1_de == 5'b00000) & (imm == 12'b000000000000);
      de.i_ecall  = (opcode == 7'b1110011) & (rd_de == 5'b00000) & (funct3 == 3'b000) & (rs1_de == 5'b00000) & (imm == 12'b000000000000);
      de.i_ebreak = (opcode == 7'b1110011) & (rd_de == 5'b00000) & (funct3 == 3'b000) & (rs1_de == 5'b00000) & (imm == 12'b000000000001);
      de.i_csrrw  = (opcode == 7'b1110011) & (funct3 == 3'b001);
      de.i_csrrs  = (opcode == 7'b1110011) & (funct3 == 3'b010);
      de.i_csrrc  = (opcode == 7'b1110011) & (funct3 == 3'b011);
      de.i_csrrwi = (opcode == 7'b1110011) & (funct3 == 3'b101);
      de.i_csrrsi = (opcode == 7'b1110011) & (funct3 == 3'b110);
      de.i_csrrci = (opcode == 7'b1110011) & (funct3 == 3'b111);
      de.i_mul    = (opcode == 7'b0110011) & (funct3 == 3'b000) & (funct7 == 7'b0000001);
      de.i_mulh   = (opcode == 7'b0110011) & (funct3 == 3'b001) & (funct7 == 7'b0000001);
      de.i_mulhsu = (opcode == 7'b0110011) & (funct3 == 3'b010) & (funct7 == 7'b0000001);
      de.i_mulhu  = (opcode == 7'b0110011) & (funct3 == 3'b011) & (funct7 == 7'b0000001);
      de.i_div    = (opcode == 7'b0110011) & (funct3 == 3'b100) & (funct7 == 7'b0000001);
      de.i_divu   = (opcode == 7'b0110011) & (funct3 == 3'b101) & (funct7 == 7'b0000001);
      de.i_rem    = (opcode == 7'b0110011) & (funct3 == 3'b110) & (funct7 == 7'b0000001);
      de.i_remu   = (opcode == 7'b0110011) & (funct3 == 3'b111) & (funct7 == 7'b0000001);


      // rs1 を使用する命令
      case (opcode)
        7'b1100111, // JALR
        7'b1100011, // BRANCH
        7'b0000011, // LOAD
        7'b0100011, // STORE
        7'b0010011, // OP-IMM
        7'b0110011: // OP (R-type / M-ext)
            de.uses_rs1 = 1'b1;
        7'b1110011: // SYSTEM (csrrw, csrrs, csrrc のみ rs1 を使用)
            de.uses_rs1 = (funct3 != 3'b000) && (funct3[2] == 1'b0);
        default:
            de.uses_rs1 = 1'b0;
      endcase

      // rs2 を使用する命令
      case (opcode)
        7'b1100011, // BRANCH
        7'b0100011, // STORE
        7'b0110011: // OP (R-type / M-ext)
            de.uses_rs2 = 1'b1;
        default:
            de.uses_rs2 = 1'b0;
      endcase

      a_j = (rs1_de == 0) ? 0 : (!is_load_ex & is_write_back_ex & (rd_ex == rs1_de)) ? alu_out_ex : 
                                (!is_load_mem & is_write_back_mem & (rd_mem == rs1_de)) ? alu_out_mem : 
                                (is_write_back_wb & (rd_wb == rs1_de)) ? write_back_data : regfile[rs1_de]; 
      
      b_j = (rs2_de == 0) ? 0 : (!is_load_ex & is_write_back_ex & (rd_ex == rs2_de)) ? alu_out_ex : 
                                (!is_load_mem & is_write_back_mem & (rd_mem == rs2_de)) ? alu_out_mem :
                                (is_write_back_wb & (rd_wb == rs2_de)) ? write_back_data : regfile[rs2_de];  

      //is_stoll_j  = ((de.i_beq | de.i_bne | de.i_blt | de.i_bge | de.i_bltu | de.i_bgeu) & is_load_ex & ((rd_ex == rs1_de) | (rd_ex == rs2_de)))  |
        //            ((de.i_beq | de.i_bne | de.i_blt | de.i_bge | de.i_bltu | de.i_bgeu) & is_load_mem & ((rd_mem == rs1_de) | (rd_mem == rs2_de))) |
          //          (de.i_jalr & is_load_ex & (rd_ex == rs1_de)) |
            //        (de.i_jalr & is_load_mem & (rd_mem == rs1_de));

      j_uses_rs1 = de.i_beq | de.i_bne | de.i_blt | de.i_bge | de.i_bltu | de.i_bgeu | de.i_jalr;
      j_uses_rs2 = de.i_beq | de.i_bne | de.i_blt | de.i_bge | de.i_bltu | de.i_bgeu;

      is_stoll_j = valid_de && (
        (valid_ex && is_load_ex && (rd_ex != 0) && ((j_uses_rs1 && rd_ex == rs1_de) || (j_uses_rs2 && rd_ex == rs2_de))) ||
        (is_load_mem && (rd_mem != 0) && ((j_uses_rs1 && rd_mem == rs1_de) || (j_uses_rs2 && rd_mem == rs2_de))));

      case(1'b1)
        de.i_beq: begin                                   
          if (a_j == b_j) begin
            //alu_out_ex = 1;
            is_jump = 1;
            jump_addr = pc_de + broffset_de; 
          end
        end
        de.i_bne: begin                                   
          if (a_j != b_j)begin
           //alu_out_ex = 1;
           is_jump = 1;
           jump_addr = pc_de + broffset_de; 
          end
        end
        de.i_blt: begin                                   
          if ($signed(a_j) < $signed(b_j))begin
            //alu_out_ex = 1;
            is_jump = 1;
            jump_addr = pc_de + broffset_de; 
          end
        end
        de.i_bge: begin                                   
          if ($signed(a_j) >= $signed(b_j))begin
            //alu_out_ex = 1;
            is_jump = 1;
            jump_addr = pc_de + broffset_de; 
          end
        end
        de.i_bltu: begin                                  
          if ({1'b0, a_j} < {1'b0, b_j})begin
            //alu_out_ex = 1;
            is_jump = 1;
            jump_addr = pc_de + broffset_de;
          end
           
        end
        de.i_bgeu: begin                                  
          if ({1'b0, a_j} >= {1'b0, b_j})begin
            //alu_out_ex = 1;
            is_jump = 1;
            jump_addr = pc_de + broffset_de;
           end
           
        end
        de.i_jal: begin                                   
          alu_out_de = pc_plus_de;                       // set pc+4 to link register
          is_write_back_de = 1;
          jump_addr = pc_de + jaloffset_de; 
          is_jump = 1;
        end
        de.i_jalr: begin                                  
          alu_out_de = pc_plus_de;                       // set pc+4 to link register
          is_write_back_de = 1;
          jump_addr = (a_j + simm_de) & 32'hfffffffe; 
          is_jump = 1;
        end

      endcase
      branch_bad_de = is_jump && (jump_addr[1:0] != 0);
      if (reset || stopping || fault || !valid_de || is_stoll || is_stoll_j || branch_bad_de)
          is_jump = 0;
      if (fence_redirect && !reset && !fault) begin
          is_jump = 1;
          jump_addr = pc_plus_ex;
          branch_bad_de = 0;
      end

    end

    // DECODE/EXECUTE pipline reg
    de_ex_pipeline_reg ex;
    reg [31:0] a_ex;
    reg [31:0] b_ex;
    reg [31:0] jaloffset_ex;
    reg [31:0] broffset_ex;
    reg [4:0]  shamt_ex; 
    reg [31:0] simm_ex;
    reg [31:0] uimm_ex; 
    reg [31:0] stimm_ex; 
    reg [4:0]  rd_ex;
    reg [4:0]  rs1_ex;
    reg [4:0]  rs2_ex;    
    reg [31:0] pc_ex;   
    reg [31:0] pc_plus_ex;

    always_ff @(posedge clk) begin
        if (reset || stopping || fault || fence_redirect) begin
            valid_ex <= 0;
            a_ex <= 0;
            b_ex <= 0;
            jaloffset_ex <= 0;
            broffset_ex <= 0;
            shamt_ex <= 0;
            simm_ex <= 0;
            uimm_ex <= 0;
            stimm_ex <= 0;
            rd_ex <= 0;
            rs1_ex <= 0;
            rs2_ex <= 0;
            pc_ex <= 0;
            pc_plus_ex <= 0;
            ex <= '0;
            is_write_back_reg <= 0; alu_out_reg <= 0; branch_bad_ex <= 0;
        end else if (is_stoll || execute_wait) begin
            // Preserve operands already supplied by WB while waiting for a load.
            a_ex <= a;
            b_ex <= b;
        end else if (is_stoll_j) begin
            valid_ex <= 0;
            a_ex <= 0;
            b_ex <= 0;
            jaloffset_ex <= 0;
            broffset_ex <= 0;
            shamt_ex <= 0;
            simm_ex <= 0;
            uimm_ex <= 0;
            stimm_ex <= 0;
            rd_ex <= 0;
            rs1_ex <= 0;
            rs2_ex <= 0;
            pc_ex <= 0;
            pc_plus_ex <= 0;
            ex <= '0;
            is_write_back_reg <= 0; alu_out_reg <= 0; branch_bad_ex <= 0;
        end else begin
            valid_ex <= valid_de;
            a_ex <= a_de;
            b_ex <= b_de;
            jaloffset_ex <= jaloffset_de;
            broffset_ex <= broffset_de;
            shamt_ex <= shamt_de;
            simm_ex <= simm_de;
            uimm_ex <= uimm_de;
            stimm_ex <= stimm_de;
            rd_ex <= rd_de;
            rs1_ex <= rs1_de;
            rs2_ex <= rs2_de;
            pc_ex <= pc_de;
            pc_plus_ex <= pc_plus_de;
            ex <= de;
            is_write_back_reg <= is_write_back_de; alu_out_reg <= alu_out_de;
            branch_bad_ex <= branch_bad_de;
        end
    end

    // EXECUTE STATGE
    reg [31:0] a;
    reg [31:0] b;

    // output
    reg [63:0] mul;     
    reg is_load_ex;
    reg is_store_ex;
    reg is_write_back_ex;             
    reg [31:0] alu_out_ex;         
    reg [3:0] wmem;
    reg [4:0] rmem_ex;
    reg [31:0] mem_addr_ex;
    reg [31:0] store_data_ex;
    
    reg is_write_back_reg;
    reg [31:0] alu_out_reg;

    reg is_mmio_ex;

    always_comb begin
        fault = 0;
        fault_cause = 0;
        alu_out_ex = 0;                                             
        mem_addr_ex  = 0;                                     
        is_write_back_ex = 0;                                    
        wmem = 0;                                          
        rmem_ex = 0;
        uart_en = 0;
        uart_tx_data = 0;
        //jump_addr = 0;
        mul = 0;
        is_load_ex = 0;
        is_store_ex = 0;
        store_data_ex = 0;

        is_mmio_ex = 0;


        // forwarding 
        a = (rs1_ex == 0) ? 0 : (!is_load_mem & is_write_back_mem & (rd_mem == rs1_ex)) ? alu_out_mem : (is_write_back_wb & (rd_wb == rs1_ex)) ? write_back_data : a_ex;
        b = (rs2_ex == 0) ? 0 : (!is_load_mem & is_write_back_mem & (rd_mem == rs2_ex)) ? alu_out_mem : (is_write_back_wb & (rd_wb == rs2_ex)) ? write_back_data : b_ex;
        
        // stoll
        is_stoll = valid_ex && is_load_mem && (rd_mem != 0) && ((ex.uses_rs1 && rd_mem == rs1_ex) || (ex.uses_rs2 && rd_mem == rs2_ex));

        case (1'b1)
            ex.i_add: begin                                   
              alu_out_ex = a + b;
              is_write_back_ex = 1; 
            end                           

            ex.i_sub: begin                                   
              alu_out_ex = a - b;
              is_write_back_ex = 1;                  
            end                         

            ex.i_and: begin                                   
              alu_out_ex = a & b;
              is_write_back_ex = 1;                  
            end                          

            ex.i_or: begin                                    
              alu_out_ex = a | b;
              is_write_back_ex = 1; 
            end

            ex.i_xor: begin                                   
              alu_out_ex = a ^ b;
              is_write_back_ex = 1;   
            end
            
            ex.i_sll: begin                                   
              alu_out_ex = a << b[4:0];
              is_write_back_ex = 1; 
            end

            ex.i_srl: begin                                   
              alu_out_ex = a >> b[4:0];
              is_write_back_ex = 1; 
            end

            ex.i_sra: begin                                   
              alu_out_ex = $signed(a) >>> b[4:0];
              is_write_back_ex = 1; 
            end

            ex.i_slli: begin                                  
              alu_out_ex = a << shamt_ex;
              is_write_back_ex = 1; 
            end

            ex.i_srli: begin                                  
              alu_out_ex = a >> shamt_ex;
              is_write_back_ex = 1; 
            end

            ex.i_srai: begin                                  
              alu_out_ex = $signed(a) >>> shamt_ex;
              is_write_back_ex = 1; 
            end

            ex.i_slt: begin                                   
              if ($signed(a) < $signed(b)) alu_out_ex = 1; 
          is_write_back_ex = 1;
            end

            ex.i_sltu: begin                                  
              if ({1'b0,a} < {1'b0,b}) alu_out_ex = 1; 
          is_write_back_ex = 1;
            end

            ex.i_addi: begin                                  
              alu_out_ex = a + simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_andi: begin                                  
              alu_out_ex = a & simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_ori: begin                                  
              alu_out_ex = a | simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_xori: begin                                  
              alu_out_ex = a ^ simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_slti: begin                                  
              if ($signed(a) < $signed(simm_ex)) alu_out_ex = 1; 
          is_write_back_ex = 1;
            end

            ex.i_sltiu: begin                                 
              if ({1'b0,a} < {1'b0,simm_ex}) 
                alu_out_ex = 1; 
          is_write_back_ex = 1;
                end

            ex.i_lw: begin                                    // load 4bytes
              alu_out_ex = a + simm_ex;                        
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = 5'b01111;                             
              is_write_back_ex = 1;
              is_load_ex = 1;                       
            end               

            ex.i_lbu: begin                                   // load 1byte unsigned
              alu_out_ex = a + simm_ex;                        
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};              
              rmem_ex = 5'b00001 << alu_out_ex[1:0];
              is_write_back_ex = 1;
              is_load_ex = 1;                     
            end

            ex.i_lb: begin                                     // load 1byte
              alu_out_ex = a + simm_ex;                         
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = (5'b00001 << alu_out_ex[1:0]) | 5'b10000;
              is_write_back_ex = 1; 
              is_load_ex = 1;                   
            end

            ex.i_lhu: begin                                    // load 2bytes unsigned
              alu_out_ex = a + simm_ex;                         
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = 5'b00011 << {alu_out_ex[1],1'b0}; 
              is_write_back_ex = 1; 
              is_load_ex = 1;                   
            end

            ex.i_lh: begin                                     // load 2bytes 
              alu_out_ex = a + simm_ex;                         
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = (5'b00011 << {alu_out_ex[1],1'b0}) | 5'b10000; 
              is_write_back_ex = 1; 
              is_load_ex = 1;                 
            end

            ex.i_sb: begin                                    // 1 byte store
              alu_out_ex = a + stimm_ex;
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              wmem    = 4'b0001 << alu_out_ex[1:0];         // Which Byte position is it stored to?
              is_store_ex = 1;

              case(wmem)
                4'b0001: store_data_ex = {24'b0, b[7:0]};
                4'b0010: store_data_ex = {16'b0, b[7:0], 8'b0};
                4'b0100: store_data_ex = {8'b0, b[7:0], 16'b0};
                4'b1000: store_data_ex = {b[7:0], 24'b0};
                default: store_data_ex = 0;
              endcase

              if (!AXI_MMIO && (alu_out_ex == UART_TX_ADDR)) begin
                   is_store_ex = 0;
                   uart_en = 1'b1;
                   uart_tx_data = store_data_ex[7:0];
              end
            end

            ex.i_sh: begin                                    // 2 bytes store
              alu_out_ex = a + stimm_ex;
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              wmem = 4'b0011 << {alu_out_ex[1], 1'b0};        // Which Byte position is it sorted to?
              is_store_ex = 1;

              case(wmem)
                4'b0011: store_data_ex = {16'b0, b[15:0]};
                4'b1100: store_data_ex = {b[15:0],16'b0};   
                default: store_data_ex = 0;

              endcase
            end

            ex.i_sw: begin                                    // 4 bytes store
              alu_out_ex = a + stimm_ex;
              mem_addr_ex  = {2'b0, alu_out_ex[31:2]};
              wmem = 4'b1111;                              // Which Byte position is it sorted to?
              is_store_ex = 1;
              store_data_ex = b; 
            end

            //ex.i_beq: begin                                   
            //  if (a == b) begin
            //    alu_out_ex = 1;
            //    is_jump = 1;
            //    jump_addr = pc_ex + broffset_ex; 
            //  end
            //end
//
            //ex.i_bne: begin                                   
            //  if (a != b)begin
            //   alu_out_ex = 1;
            //   is_jump = 1;
            //   jump_addr = pc_ex + broffset_ex; 
            //  end
            //end
//
            //ex.i_blt: begin                                   
            //  if ($signed(a) < $signed(b))begin
            //    alu_out_ex = 1;
            //    is_jump = 1;
            //    jump_addr = pc_ex + broffset_ex; 
            //  end
            //end
//
            //ex.i_bge: begin                                   
            //  if ($signed(a) >= $signed(b))begin
            //    alu_out_ex = 1;
            //    is_jump = 1;
            //    jump_addr = pc_ex + broffset_ex; 
            //  end
            //end
//
            //ex.i_bltu: begin                                  
            //  if ({1'b0,a} < {1'b0,b})begin
            //    alu_out_ex = 1;
            //    is_jump = 1;
            //    jump_addr = pc_ex + broffset_ex;
            //  end
            //   
            //end
//
            //ex.i_bgeu: begin                                  
            //  if ({1'b0,a} >= {1'b0,b})begin
            //    alu_out_ex = 1;
            //    is_jump = 1;
            //    jump_addr = pc_ex + broffset_ex;
            //   end
            //   
            //end

            ex.i_auipc: begin                                 
              alu_out_ex = pc_ex + uimm_ex;
              is_write_back_ex = 1; 
            end
              
            ex.i_lui: begin                                   
              alu_out_ex = uimm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_jal: begin                                   
              alu_out_ex = alu_out_reg;                       // set pc+4 to link register
              is_write_back_ex = is_write_back_reg;
            //  jump_addr = pc_ex + jaloffset_ex; 
            //  is_jump = 1;
            end
            ex.i_jalr: begin                                  
              alu_out_ex = alu_out_reg;                       // set pc+4 to link register
              is_write_back_ex = is_write_back_reg;
            //  jump_addr = (a + simm_ex) & 32'hfffffffe; 
            //  is_jump = 1;
            end
            
            ex.i_mul: begin
                mul = $signed(a) * $signed(b);
                alu_out_ex = mul[31:0]; 
                is_write_back_ex = 1;
            end
            
            ex.i_mulh: begin
                mul = $signed({{32{a[31]}}, a}) * $signed({{32{b[31]}}, b});
                alu_out_ex = mul[63:32]; 
                is_write_back_ex = 1;
                
            end
            
            ex.i_mulhsu: begin
                mul = $signed({{32{a[31]}}, a}) * $signed({32'b0, b});
                alu_out_ex = mul[63:32];
                is_write_back_ex = 1;
            end
            
            ex.i_mulhu: begin
                mul = a * b;
                alu_out_ex = mul[63:32];
                is_write_back_ex = 1;
            end
            
            ex.i_div, ex.i_divu, ex.i_rem, ex.i_remu: begin
                alu_out_ex = (ex.i_rem || ex.i_remu) ? div_remainder : div_quotient;
                is_write_back_ex = div_done;
            end
            ex.i_fence, ex.i_fencei: begin end
            ex.i_ecall: begin fault = 1; fault_cause = 11; end
            ex.i_ebreak: begin fault = 1; fault_cause = 3; end
            ex.i_beq, ex.i_bne, ex.i_blt, ex.i_bge, ex.i_bltu, ex.i_bgeu: begin end
            default: begin fault = 1; fault_cause = 2; end
        endcase

        // Reject misaligned accesses instead of silently rounding the address down.
        // Only SB to the UART transmit register is supported MMIO.
        is_mmio_ex = !AXI_MMIO && ex.i_sb && (alu_out_ex == UART_TX_ADDR);

        if ((is_load_ex || is_store_ex) &&
            (((ex.i_lh || ex.i_lhu || ex.i_sh) && alu_out_ex[0]) ||
             ((ex.i_lw || ex.i_sw) && (alu_out_ex[1:0] != 0)))) begin
            fault = 1;
            fault_cause = is_store_ex ? 6 : 4;
        end else if ((is_load_ex || is_store_ex) && !(AXI_MMIO && ((alu_out_ex & MMIO_MASK) == MMIO_BASE)) && !is_mmio_ex && (alu_out_ex[31:14] != 0)) begin
            fault = 1;
            fault_cause = is_store_ex ? 7 : 5;
        end

        if (branch_bad_ex) begin
            fault = 1;
            fault_cause = 0;
        end
        if ((pc_ex[31:14] != 0) || (pc_ex[1:0] != 0)) begin
            fault = 1;
            fault_cause = (pc_ex[1:0] != 0) ? 0 : 1;
        end

        mmio_access = !reset && !stopping && !is_stoll && valid_ex && !fault &&
                      (is_load_ex || is_store_ex) && (AXI_MMIO && ((alu_out_ex & MMIO_MASK) == MMIO_BASE));
        if (mmio_access && mmio_ready && mmio_error) begin
            fault = 1;
            fault_cause = is_store_ex ? 7 : 5;
        end

        // No architectural side effects during reset, after a halt, or on a fault.
        if (!valid_ex || is_stoll) begin
            fault = 0;
            fault_cause = 0;
        end
        if (reset || stopping || fault || !valid_ex || is_stoll) begin
            is_write_back_ex = 0;
            is_store_ex = 0;
            is_load_ex = 0;
            rmem_ex = 0;
            wmem = 0;
            uart_en = 0;
            uart_tx_data = 0;
        end
    end
    
    // MEM STAGE
    reg is_store_mem;
    reg is_load_mem;
    reg [4:0] rd_mem;
    reg is_write_back_mem;             
    reg [31:0] alu_out_mem;     
    reg [3:0] wmem_mem;
    reg [4:0] rmem_mem;
    reg [31:0] mem_addr_mem;
    reg [31:0] store_data_mem;
    wire [31:0] load_data_mem;

    // execute/mem pipline
    always@(posedge clk)begin
      if(reset || stopping || fault || is_stoll || execute_wait)begin
        wmem_mem <= 0;
        is_store_mem      <= 0;
        is_load_mem       <= 0;
        rd_mem            <= 0;
        is_write_back_mem <= 0;
        alu_out_mem       <= 0;
        rmem_mem          <= 0;
        mem_addr_mem      <= 0;
        store_data_mem    <= 0;
        
      end else begin
        wmem_mem <= wmem;
        is_store_mem      <= is_store_ex && !mmio_access;
        is_load_mem       <= is_load_ex;
        rd_mem            <= rd_ex;
        is_write_back_mem <= is_write_back_ex;
        alu_out_mem       <= alu_out_ex;
        rmem_mem          <= rmem_ex;
        mem_addr_mem      <= mem_addr_ex;
        store_data_mem    <= store_data_ex;

      end
    end

    reg is_write_back_wb;
    reg [4:0] rd_wb;
    reg [31:0] alu_out_wb;
    reg mmio_load_mem, mmio_load_wb;
    reg [31:0] mmio_word_mem, mmio_word_wb;
    always_ff @(posedge clk) begin
        if (reset) begin
            mmio_load_mem <= 0;
            mmio_load_wb <= 0;
        end else begin
            mmio_load_mem <= mmio_access && mmio_ready && !mmio_error && is_load_ex;
            mmio_load_wb <= mmio_load_mem;
            mmio_word_mem <= mmio_rdata;
            mmio_word_wb <= mmio_word_mem;
        end
    end

    reg is_load_wb;
    reg [31:0] load_data_wb;
    reg [4:0] rmem_wb;

    // mem/write back pipline
    always_ff @(posedge clk) begin
        if (reset || trap) begin
            is_write_back_wb <= 0; is_load_wb <= 0;
            alu_out_wb <= 0; rd_wb <= 0; rmem_wb <= 0;
        end else begin
            is_write_back_wb <= is_write_back_mem;
            is_load_wb <= is_load_mem;
            alu_out_wb <= alu_out_mem;
            rd_wb <= rd_mem;
            rmem_wb <= rmem_mem;
        end
    end

    always_comb begin
      case (rmem_wb) 
        // unsgigned 1 byte
        5'b00001: load_data_wb = {24'h0, load_data_mem[7:0]};
        5'b00010: load_data_wb = {24'h0, load_data_mem[15:8]};
        5'b00100: load_data_wb = {24'h0, load_data_mem[23:16]};
        5'b01000: load_data_wb = {24'h0, load_data_mem[31:24]};
        // signed 1 byte
        5'b10001: load_data_wb = {{24{load_data_mem[7]}}, load_data_mem[7:0]};
        5'b10010: load_data_wb = {{24{load_data_mem[15]}}, load_data_mem[15:8]};
        5'b10100: load_data_wb = {{24{load_data_mem[23]}}, load_data_mem[23:16]};
        5'b11000: load_data_wb = {{24{load_data_mem[31]}}, load_data_mem[31:24]};
        // unsigned 2 bytes
        5'b00011: load_data_wb = {16'h0, load_data_mem[15:0]};  
        5'b01100: load_data_wb = {16'h0, load_data_mem[31:16]}; 
        // signed 2 bytes
        5'b10011: load_data_wb = {{16{load_data_mem[15]}}, load_data_mem[15:0]};  
        5'b11100: load_data_wb = {{16{load_data_mem[31]}}, load_data_mem[31:16]}; 
        // 4 bytes
        5'b01111: load_data_wb = load_data_mem;
        default:  load_data_wb = 0;    
      endcase
    end

    // WRITE BACK STAGE
    wire [31:0] write_back_data = is_load_wb ? load_data_wb : alu_out_wb;

    always_ff @ (posedge clk) begin
        if (!reset && !trap && is_write_back_wb && (rd_wb != 0)) begin                 // rd_de = 0 is zero register, so cannot write back.
            regfile[rd_wb] <= write_back_data;                 
        end
    end

endmodule