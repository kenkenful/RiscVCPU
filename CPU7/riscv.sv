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
    dmem_write_mask,
    dmem_load,
    dmem_addr,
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
        .start(div_wait && !div_busy && !reset && !fault && !trap),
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
    assign mmio_wdata = store_data;
    assign mmio_wstrb = wmem;

    output wire mmio_valid, mmio_write;
    output wire [31:0] mmio_addr, mmio_wdata;
    output wire [3:0] mmio_wstrb;
    input wire mmio_ready, mmio_error;
    input wire [31:0] mmio_rdata;

    output wire dmem_store;
    output wire [3:0] dmem_write_mask;
    output wire dmem_load;
    output wire [31:0] dmem_addr;
    output wire [31:0] dmem_write_data;
    input wire [31:0] dmem_read_data;


    input wire clk;             // clock 
    input wire reset;           // reset
    output reg uart_en;
    output reg [7:0] uart_tx_data;
    output reg trap;
    output reg [3:0] trap_cause;
    reg fault;
    reg [3:0] fault_cause;
    // Valid bits distinguish pipeline bubbles from illegal instructions.
    reg valid_de;
    reg valid_ex;
    
    reg [31:0] pc;        
    reg [31:0] jump_addr;
    reg  is_jump;
          
    wire [31:0] pc_plus = pc + 4;
    wire [31:0] next_pc = (is_jump) ? jump_addr : pc_plus ;
    
    // pc
    always_ff @ (posedge clk) begin
        if (reset) begin
            pc <= 0;
            trap <= 0;
            trap_cause <= 0;
        end else if (!trap) begin
            if (fault) begin
                pc <= pc_ex;
                trap <= 1;
                trap_cause <= fault_cause;
            end else if (!execute_wait) pc <= next_pc;
        end
    end
   
    // fetch 
    // メモリ本体はtop.svで生成し、ここでは要求・応答だけを接続します。
    assign imem_reset = reset || trap || fault;
    assign imem_jump = is_jump;
    assign imem_stall = execute_wait;
    assign imem_pc = pc;
    assign inst = imem_inst;

    // FETCH/DECODE metadata follows the synchronous instruction memory.
    always_ff @(posedge clk) begin
        if (reset || trap || fault || is_jump) begin
            valid_de <= 0;
            pc_de <= 0;
            pc_plus_de <= 0;
        end else if (!execute_wait) begin
            valid_de <= 1;
            pc_de <= pc;
            pc_plus_de <= pc_plus;
        end
    end

    wire [31:0] inst;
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
        shamt_de     = inst[24:20]; // == rs2_de;
        jaloffset_de = {{11{sign}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0}; // jal

        // forwarding 
        a_de = (rs1_de == 0) ? 0 : (is_load_wb & (rd_wb == rs1_de)) ? load_data_wb : (is_write_back_wb & (rd_wb == rs1_de)) ? alu_out_wb : regfile[rs1_de]; 
        b_de = (rs2_de == 0) ? 0 : (is_load_wb & (rd_wb == rs2_de)) ? load_data_wb : (is_write_back_wb & (rd_wb == rs2_de)) ? alu_out_wb : regfile[rs2_de];  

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
        if (reset || trap || fault || is_jump) begin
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
        end else if (execute_wait) begin
            a_ex <= a;
            b_ex <= b;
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
    reg [31:0] mem_addr;
    reg [31:0] store_data;
    
    always_comb begin                                      
        alu_out_ex = 0;                                             
        mem_addr  = 0;                                     
        is_write_back_ex = 0;                                    
        wmem = 0;                                          
        rmem_ex = 0;
        uart_en = 0;
        uart_tx_data = 0;
        jump_addr = 0;
        mul = 0;
        is_load_ex = 0;
        is_store_ex = 0;
        is_jump = 0;
        fault = 0;
        fault_cause = 0;

        // forwarding 
        a = (rs1_ex == 0) ? 0 : (is_load_wb & (rd_wb == rs1_ex)) ? load_data_wb : (is_write_back_wb & (rd_wb == rs1_ex)) ? alu_out_wb : a_ex;
        b = (rs2_ex == 0) ? 0 : (is_load_wb & (rd_wb == rs2_ex)) ? load_data_wb : (is_write_back_wb & (rd_wb == rs2_ex)) ? alu_out_wb : b_ex;

        store_data = b;                                    
        
        case (1'b1)
            ex.i_add: begin                                   // add
              alu_out_ex = a + b;
              is_write_back_ex = 1; 
            end                           

            ex.i_sub: begin                                   // sub
              alu_out_ex = a - b;
              is_write_back_ex = 1;                  
            end                         

            ex.i_and: begin                                   // and
              alu_out_ex = a & b;
              is_write_back_ex = 1;                  
            end                          

            ex.i_or: begin                                    // or
              alu_out_ex = a | b;
              is_write_back_ex = 1; 
            end

            ex.i_xor: begin                                   // xor
              alu_out_ex = a ^ b;
              is_write_back_ex = 1;   
            end
            
            ex.i_sll: begin                                   // sll
              alu_out_ex = a << b[4:0];
              is_write_back_ex = 1; 
            end

            ex.i_srl: begin                                   // srl
              alu_out_ex = a >> b[4:0];
              is_write_back_ex = 1; 
            end

            ex.i_sra: begin                                   // sra
              alu_out_ex = $signed(a) >>> b[4:0];
              is_write_back_ex = 1; 
            end

            ex.i_slli: begin                                  // slli
              alu_out_ex = a << shamt_ex;
              is_write_back_ex = 1; 
            end

            ex.i_srli: begin                                  // srli
              alu_out_ex = a >> shamt_ex;
              is_write_back_ex = 1; 
            end

            ex.i_srai: begin                                  // srai
              alu_out_ex = $signed(a) >>> shamt_ex;
              is_write_back_ex = 1; 
            end

            ex.i_slt: begin                                   // slt
              if ($signed(a) < $signed(b)) alu_out_ex = 1; 
              is_write_back_ex = 1;
            end

            ex.i_sltu: begin                                  // sltu
              if ({1'b0,a} < {1'b0,b}) alu_out_ex = 1; 
              is_write_back_ex = 1;
            end

            ex.i_addi: begin                                  // addi
              alu_out_ex = a + simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_andi: begin                                  // andi
              alu_out_ex = a & simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_ori: begin                                   // ori
              alu_out_ex = a | simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_xori: begin                                  // xori
              alu_out_ex = a ^ simm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_slti: begin                                  // slti
              if ($signed(a) < $signed(simm_ex)) alu_out_ex = 1; 
              is_write_back_ex = 1;
            end

            ex.i_sltiu: begin                                 // sltiu
              if ({1'b0,a} < {1'b0,simm_ex}) 
                alu_out_ex = 1; 
              is_write_back_ex = 1;
                end

            ex.i_lw: begin                                    // load 4bytes
              alu_out_ex = a + simm_ex;                        
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = 5'b01111;                             
              is_write_back_ex = 1;
              is_load_ex = 1;                       
            end               

            ex.i_lbu: begin                                   // load 1byte unsigned
              alu_out_ex = a + simm_ex;                        
              mem_addr  = {2'b0, alu_out_ex[31:2]};              
              rmem_ex = 5'b00001 << alu_out_ex[1:0];
              is_write_back_ex = 1;
              is_load_ex = 1;                     
            end

            ex.i_lb: begin                                     // load 1byte
              alu_out_ex = a + simm_ex;                         
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = (5'b00001 << alu_out_ex[1:0]) | 5'b10000;
              is_write_back_ex = 1; 
              is_load_ex = 1;                   
            end

            ex.i_lhu: begin                                    // load 2bytes unsigned
              alu_out_ex = a + simm_ex;                         
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = 5'b00011 << {alu_out_ex[1],1'b0}; 
              is_write_back_ex = 1; 
              is_load_ex = 1;                   
            end

            ex.i_lh: begin                                     // load 2bytes 
              alu_out_ex = a + simm_ex;                         
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              rmem_ex = (5'b00011 << {alu_out_ex[1],1'b0}) | 5'b10000; 
              is_write_back_ex = 1; 
              is_load_ex = 1;                 
            end

            ex.i_sb: begin                                    // 1 byte store
              alu_out_ex = a + stimm_ex;
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              wmem    = 4'b0001 << alu_out_ex[1:0];         // Which Byte position is it stored to?
              is_store_ex = 1;

              case(wmem)
                4'b0001: store_data = {24'b0, b[7:0]};
                4'b0010: store_data = {16'b0, b[7:0], 8'b0};
                4'b0100: store_data = {8'b0, b[7:0], 16'b0};
                4'b1000: store_data = {b[7:0], 24'b0};
                default: store_data = 0;
              endcase
              
              if (!AXI_MMIO && (alu_out_ex == UART_TX_ADDR)) begin
                   is_store_ex = 0; // UART is not RAM.
                   uart_en = 1;
                   uart_tx_data = store_data[7:0];
              end
            end

            ex.i_sh: begin                                    // 2 bytes store
              alu_out_ex = a + stimm_ex;
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              wmem = 4'b0011 << {alu_out_ex[1], 1'b0};        // Which Byte position is it sorted to?
              is_store_ex = 1;
              case(wmem)
                4'b0011: store_data = {16'b0, b[15:0]};
                4'b1100: store_data = {b[15:0],16'b0};   
                default: store_data = 0;
              endcase
            end

            ex.i_sw: begin                                    // 4 bytes store
              alu_out_ex = a + stimm_ex;
              mem_addr  = {2'b0, alu_out_ex[31:2]};
              wmem = 4'b1111;                              // Which Byte position is it sorted to?
              is_store_ex = 1;

            end

            ex.i_beq: begin                                   // beq
              if (a == b) begin
                alu_out_ex = 1;
                is_jump = 1;
                jump_addr = pc_ex + broffset_ex; 
              end
            end

            ex.i_bne: begin                                   // bne
              if (a != b)begin
               alu_out_ex = 1;
               is_jump = 1;
               jump_addr = pc_ex + broffset_ex; 
              end
            end

            ex.i_blt: begin                                   // blt
              if ($signed(a) < $signed(b))begin
                alu_out_ex = 1;
                is_jump = 1;
                jump_addr = pc_ex + broffset_ex; 
              end
            end

            ex.i_bge: begin                                   // bge
              if ($signed(a) >= $signed(b))begin
                alu_out_ex = 1;
                is_jump = 1;
                jump_addr = pc_ex + broffset_ex; 
              end
            end

            ex.i_bltu: begin                                  // bltu
              if ({1'b0,a} < {1'b0,b})begin
                alu_out_ex = 1;
                is_jump = 1;
                jump_addr = pc_ex + broffset_ex;
              end
               
            end

            ex.i_bgeu: begin                                  // bgeu
              if ({1'b0,a} >= {1'b0,b})begin
                alu_out_ex = 1;
                is_jump = 1;
                jump_addr = pc_ex + broffset_ex;
               end
               
            end

            ex.i_auipc: begin                                 // auipc
              alu_out_ex = pc_ex + uimm_ex;
              is_write_back_ex = 1; 
            end
              
            ex.i_lui: begin                                   // lui
              alu_out_ex = uimm_ex;
              is_write_back_ex = 1; 
            end

            ex.i_jal: begin                                   
              alu_out_ex = pc_plus_ex;                       // set pc+4 to link register
              is_write_back_ex = 1;
              jump_addr = pc_ex + jaloffset_ex; 
              is_jump = 1;
            end

            ex.i_jalr: begin                                  
              alu_out_ex = pc_plus_ex;                       // set pc+4 to link register
              is_write_back_ex = 1;
              jump_addr = (a + simm_ex) & 32'hfffffffe; 
              is_jump = 1;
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
            // Includes CSR instructions: Zicsr is not implemented by this core.
            default: begin fault = 1; fault_cause = 2; end
        endcase

        // Reject misaligned accesses instead of silently rounding the address down.
        if ((is_load_ex || is_store_ex) &&
            (((ex.i_lh || ex.i_lhu || ex.i_sh) && alu_out_ex[0]) ||
             ((ex.i_lw || ex.i_sw) && (alu_out_ex[1:0] != 0)))) begin
            fault = 1;
            fault_cause = is_store_ex ? 6 : 4;
        end else if ((is_load_ex || is_store_ex) && !(AXI_MMIO && ((alu_out_ex & MMIO_MASK) == MMIO_BASE)) && (alu_out_ex[31:17] != 0)) begin
            fault = 1;
            fault_cause = is_store_ex ? 7 : 5;
        end
        if (is_jump && (jump_addr[1:0] != 0)) begin
            fault = 1;
            fault_cause = 0;
        end
        if ((pc_ex[31:14] != 0) || (pc_ex[1:0] != 0)) begin
            fault = 1;
            fault_cause = (pc_ex[1:0] != 0) ? 0 : 1;
        end

        mmio_access = !reset && !trap && valid_ex && !fault &&
                      (is_load_ex || is_store_ex) && (AXI_MMIO && ((alu_out_ex & MMIO_MASK) == MMIO_BASE));
        if (mmio_access && mmio_ready && mmio_error) begin
            fault = 1;
            fault_cause = is_store_ex ? 7 : 5;
        end

        // No architectural side effects during reset, after a halt, or on a fault.
        if (!valid_ex) begin
            fault = 0;
            fault_cause = 0;
        end
        if (reset || trap || fault || !valid_ex) begin
            is_write_back_ex = 0;
            is_store_ex = 0;
            is_load_ex = 0;
            rmem_ex = 0;
            wmem = 0;
            is_jump = 0;
            uart_en = 0;
            uart_tx_data = 0;
        end
    end
    
    // MEM STAGE
    wire [31:0] load_data_mem;
    reg [31:0] load_data_wb;

    // メモリ本体はtop.svで生成し、ここでは要求・応答だけを接続します。
    assign dmem_store = is_store_ex && !mmio_access;
    assign dmem_write_mask = wmem;
    assign dmem_load = is_load_ex && !mmio_access;
    assign dmem_addr = mem_addr;
    assign dmem_write_data = store_data;
    reg mmio_load_wb;
    reg [31:0] mmio_word_wb;
    always_ff @(posedge clk) begin
        mmio_load_wb <= !reset && mmio_access && mmio_ready && !mmio_error && is_load_ex;
        mmio_word_wb <= mmio_rdata;
    end
    assign load_data_mem = mmio_load_wb ? mmio_word_wb : dmem_read_data;

    // EXE,MEM/WB pipline reg
    reg is_write_back_wb;
    reg [4:0] rd_wb;
    reg [31:0] alu_out_wb;
    reg is_load_wb;
    reg [4:0] rmem_wb;

    always_ff @(posedge clk) begin
        if (reset || trap || fault || execute_wait) begin
            is_write_back_wb <= 0;
            is_load_wb <= 0;
            alu_out_wb <= 0;
            rd_wb <= 0;
            rmem_wb <= 0;
        end else begin
            is_write_back_wb <= is_write_back_ex;
            is_load_wb <= is_load_ex;
            alu_out_wb <= alu_out_ex;
            rd_wb <= rd_ex;
            rmem_wb <= rmem_ex;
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

    // An older WB instruction still retires when the current EX instruction faults.
    always_ff @ (posedge clk) begin
        if (!reset && !trap && is_write_back_wb && (rd_wb != 0)) begin                 // rd_de = 0 is zero register, so cannot write back.
            regfile[rd_wb] <= write_back_data;                 
        end
    end

endmodule
