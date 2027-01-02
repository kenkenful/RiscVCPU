`ifndef _define_
`define _define_

// Instruction and data memory
parameter data_width = 32;
parameter inst_addr_width = 12;   // 4k * 4 bytes = 16k
parameter total_addr_width = 15;  // 32k * 4bytes = 128k

// メモリ範囲の終端は「最後の要素の次」。mem_addrはワード番号、PC/ALUはバイトアドレスです。
localparam INST_WORD_COUNT = 2 ** inst_addr_width;
localparam [31:0] INST_BYTE_END = INST_WORD_COUNT * (data_width / 8);
// 統合メモリ：命令とデータが同じ領域を参照します。
localparam DATA_WORD_START = 0;
localparam DATA_WORD_END = INST_WORD_COUNT;
localparam [31:0] DATA_BYTE_START = DATA_WORD_START * (data_width / 8);
localparam [31:0] DATA_BYTE_END = DATA_WORD_END * (data_width / 8);

// CPU mode
parameter USER_MODE       = 2'b00;
parameter HYPERVISOR_MODE = 2'b01; // 旧版との定義互換
localparam [1:0] SUPERVISOR_MODE = 2'b01;
parameter MACHINE_MODE    = 2'b11;

//　interrupt mode
parameter VECTOR_MODE = 1;
parameter DIRECT_MODE = 0;

// INTERRUPT_CODE
parameter MACHINE_TIMER_INTERRUPT    = 7;
localparam [3:0] MACHINE_SOFTWARE_INTERRUPT = 4'd3;
localparam [3:0] MACHINE_EXTERNAL_INTERRUPT = 4'd11;
localparam [31:0] MACHINE_INTERRUPT_ENABLE_MASK = 32'h0000_0888;


// Exception Code
parameter INSTRUCTION_ADDR_MISSALIGN = 0;
parameter INSTRUCTION_ACCESS_FAULT   = 1;
parameter ILLEGAL_INSTRUCTION        = 2;
parameter BREAKPOINT                 = 3;
parameter LOAD_ADDR_MISSALIGNED      = 4;
parameter LOAD_ACCESS_FAULT          = 5;
parameter STORE_AMO_ADDR_MISSALIGN   = 6;
parameter STORE_AMO_ACCESS_FAULT     = 7;
parameter ECALL_ENVIROMENT_FROM_U    = 8;
parameter ECALL_ENVIROMENT_FROM_S    = 9;
parameter ECALL_ENVIROMENT_FROM_M    = 11;
parameter INSTRUCTION_PAGE_FAULT     = 12;
parameter LOAD_PAGE_FAULT            = 13;
parameter STORE_AMO_PAGE_FAULT       = 15;
parameter NOT_DEFINED                = 16;

localparam [31:0] WFI_INSTRUCTION = 32'h1050_0073;

// memory mapped
// AXI Interconnectに割り当てるDDR2の128 MiB領域です。
localparam [31:0] DDR_BASE = 32'h8000_0000;
localparam [31:0] DDR_END  = 32'h8800_0000;

localparam [31:0] UART_MMIO_BASE = 32'h4060_0000;
localparam [31:0] SPI_MMIO_BASE = 32'h44a0_0000;
localparam [31:0] AXI_MMIO_MASK = 32'hffff_0000;
parameter UART_TX_ADDR      = UART_MMIO_BASE + 32'h4;
parameter MTIME_ADDR        = 32'h20000020;
parameter MTIMECMP_ADDR     = 32'h20000040;

// 単一hart用CLINTのレジスタ配置。
localparam [31:0] CLINT_BASE = 32'h2000_0000;
localparam [31:0] CLINT_MSIP_ADDR = CLINT_BASE;
localparam [31:0] CLINT_MTIME_ADDR = CLINT_BASE + 32'hbff8;
localparam [31:0] CLINT_MTIMECMP_ADDR = CLINT_BASE + 32'h4000;

// 単一hart・MモードのPLIC。UARTをソース1に接続する。
localparam [31:0] PLIC_BASE = 32'h0c00_0000;
localparam [31:0] PLIC_END = 32'h0c40_0000;
localparam [31:0] PLIC_UART_ID = 32'd1;
localparam [31:0] PLIC_PRIORITY_ADDR = PLIC_BASE + 32'h000004;
localparam [31:0] PLIC_PENDING_ADDR = PLIC_BASE + 32'h001000;
localparam [31:0] PLIC_ENABLE_ADDR = PLIC_BASE + 32'h002000;
localparam [31:0] PLIC_THRESHOLD_ADDR = PLIC_BASE + 32'h200000;
localparam [31:0] PLIC_CLAIM_ADDR = PLIC_BASE + 32'h200004;

// Supervisor CSRとSv32。
localparam [11:0] SSTATUS_ADDR = 12'h100, SIE_ADDR = 12'h104, STVEC_ADDR = 12'h105,
                  SSCRATCH_ADDR = 12'h140, SEPC_ADDR = 12'h141, SCAUSE_ADDR = 12'h142,
                  STVAL_ADDR = 12'h143, SIP_ADDR = 12'h144, SATP_ADDR = 12'h180,
                  MEDELEG_ADDR = 12'h302, MIDELEG_ADDR = 12'h303;
localparam [31:0] SSTATUS_MASK = 32'h000c_0122;
localparam [31:0] SUPERVISOR_INTERRUPT_MASK = 32'h0000_0222;
localparam [31:0] EXCEPTION_DELEGATION_MASK = 32'h0000_b3ff;
localparam [31:0] SRET_INSTRUCTION = 32'h1020_0073;
localparam [6:0] SFENCE_VMA_FUNCT7 = 7'b0001001;

// Legacy VirtIO MMIOとDDR上のRAMディスク（末尾付近の1 MiB）。
localparam [31:0] VIRTIO_BASE = 32'h1000_1000;
localparam [31:0] VIRTIO_END = VIRTIO_BASE + 32'h1000;
localparam [31:0] VIRTIO_DISK_BASE = 32'h87e0_0000;
localparam [31:0] VIRTIO_DISK_BYTES = 32'h0010_0000;

// csr register
parameter MSTATUS_ADDR   = 12'h300;
parameter MISA_ADDR      = 12'h301;
// MXL=1（RV32）、拡張ビットはU・S・M・I・A。
localparam [31:0] MISA_VALUE = 32'h4014_1101;
parameter MIE_ADDR       = 12'h304;
parameter MTVEC_ADDR     = 12'h305;
parameter MSCRATCH_ADDR  = 12'h340;
parameter MEPC_ADDR      = 12'h341;
parameter MCAUSE_ADDR    = 12'h342;
parameter MTVAL_ADDR     = 12'h343;
parameter MIP_ADDR       = 12'h344;

parameter PMPCFG0        = 12'h3A0;
parameter PMPCFG1        = 12'h3A1;
parameter PMPCFG2        = 12'h3A2;
parameter PMPCFG3        = 12'h3A3;

parameter PMPADDR0       = 12'h3B0;
parameter PMPADDR1       = 12'h3B1;
parameter PMPADDR2       = 12'h3B2;
parameter PMPADDR3       = 12'h3B3;
parameter PMPADDR4       = 12'h3B4;
parameter PMPADDR5       = 12'h3B5;
parameter PMPADDR6       = 12'h3B6;
parameter PMPADDR7       = 12'h3B7;
parameter PMPADDR8       = 12'h3B8;
parameter PMPADDR9       = 12'h3B9;
parameter PMPADDR10      = 12'h3BA;
parameter PMPADDR11      = 12'h3BB;
parameter PMPADDR12      = 12'h3BC;
parameter PMPADDR13      = 12'h3BD;
parameter PMPADDR14      = 12'h3BE;
parameter PMPADDR15      = 12'h3BF;

parameter MVENDORID_ADDR = 12'hF11;
parameter MARCHID_ADDR   = 12'hF12;
parameter MIMPID_ADDR    = 12'hF13;
parameter MHART_ADDR     = 12'hF14;
localparam [31:0] MHART_ID = 32'd0;

// pmp
parameter PMP_NAPOT      = 8'h18;
parameter PMP_X          = 8'h4;
parameter PMP_W          = 8'h2;
parameter PMP_R          = 8'h1;


typedef struct packed{
  bit[8:0]    reserve0;   // 23-31
  bit         tsr;
  bit         tw;
  bit         tvm;
  bit         mxr;
  bit         sum;
  bit         mprv;
  bit[3:0]    reserve_fs; // 13-16
  bit[1:0]    mpp;        // priviledge state
  bit[1:0]    hpp;
  bit         spp;
  bit         mpie;       // mie value before interrupt occurs
  bit         hpie;
  bit         spie;
  bit         upie;
  bit         mie;        // interrupt enable for machine mode    0: prohibit
  bit         hie;
  bit         sie;
  bit         uie;
} mstatus_t;

typedef struct packed{
  bit[29:0] base_addr;    // 2-31
  bit[1:0]  mode;         // 0-1
} mtvec_t;

typedef struct packed{
  bit       interrupt;        // 31
  bit[30:0] exception_code;   // 0-30
} mcause_t;

typedef struct packed{
  bit [19:0] reserve6;
  bit meie;
  bit reserve5;
  bit seie;
  bit reserve4;
  bit mtie;
  bit reserve3;
  bit stie;
  bit reserve2;
  bit msie;
  bit reserve1;
  bit ssie;
  bit reserve0;

} mie_t;

typedef struct packed{
  bit [7:0] pmp3cfg;
  bit [7:0] pmp2cfg;
  bit [7:0] pmp1cfg;
  bit [7:0] pmp0cfg;
}pmpcfg;

typedef struct packed{
  bit [19:0] reserve6;
  bit meip;
  bit reserve5;
  bit seip;
  bit reserve4;
  bit mtip;           // machine mode timer interrupt pending
  bit reserve3;
  bit stip;
  bit reserve2;
  bit msip;
  bit reserve1;
  bit ssip;
  bit reserve0;
} mip_t;

typedef struct packed{
  bit[31:0] pmpcfg0;  // pmp3cfg/pmp2cfg/pmp1cfg/pmp0cfg
  bit[31:0] pmpcfg1;
  bit[31:0] pmpcfg2;
  bit[31:0] pmpcfg3;

  bit[31:0] pmpaddr0;
  bit[31:0] pmpaddr1;
  bit[31:0] pmpaddr2;
  bit[31:0] pmpaddr3;
  bit[31:0] pmpaddr4;
  bit[31:0] pmpaddr5;
  bit[31:0] pmpaddr6;
  bit[31:0] pmpaddr7;
  bit[31:0] pmpaddr8;
  bit[31:0] pmpaddr9;
  bit[31:0] pmpaddr10;
  bit[31:0] pmpaddr11;
  bit[31:0] pmpaddr12;
  bit[31:0] pmpaddr13;
  bit[31:0] pmpaddr14;
  bit[31:0] pmpaddr15;

  mstatus_t  mstatus;
  mie_t      mie;
  mtvec_t    mtvec;
  bit[31:0]  mscratch;
  bit[31:0]  mepc;
  mcause_t   mcause;
  bit[31:0]  mtval;
  mip_t      mip;
}csr_reg_t;

typedef struct packed{
    reg i_auipc ;
    reg i_lui   ;
    reg i_jal   ;
    reg i_jalr  ;
    reg i_beq   ;
    reg i_bne   ;
    reg i_blt   ;
    reg i_bge   ;
    reg i_bltu  ;
    reg i_bgeu  ;
    reg i_lb    ;
    reg i_lh    ;
    reg i_lw    ;
    reg i_lbu   ;
    reg i_lhu   ;
    reg i_sb    ;
    reg i_sh    ;
    reg i_sw    ;
    reg i_addi  ;
    reg i_slti  ;
    reg i_sltiu ;
    reg i_xori  ;
    reg i_ori   ;
    reg i_andi  ;
    reg i_slli  ;
    reg i_srli  ;
    reg i_srai  ;
    reg i_add   ;
    reg i_sub   ;
    reg i_sll   ;
    reg i_slt   ;
    reg i_sltu  ;
    reg i_xor   ;
    reg i_srl   ;
    reg i_sra   ;
    reg i_or    ;
    reg i_and   ;
    reg i_fence ;
    reg i_fencei;
    reg i_ecall ;
    reg i_ebreak;
    reg i_csrrw ;
    reg i_csrrs ;
    reg i_csrrc ;
    reg i_csrrwi;
    reg i_csrrsi;
    reg i_csrrci;
    reg i_mul   ;
    reg i_mulh  ;
    reg i_mulhsu;
    reg i_mulhu ;
    reg i_div   ;
    reg i_divu  ;
    reg i_rem   ;
    reg i_remu  ;
    reg i_mret  ;
    reg i_amoadd;
    reg i_amoand;
    reg i_amomax;
    reg i_amomaxu;
    reg i_amomin;
    reg i_amominu;
    reg i_amomor;
    reg i_amoswap;
    reg i_amoxor;
    reg i_lr    ;
    reg i_sc    ;
    reg uses_rs1;
    reg uses_rs2;
}de_ex_pipeline_reg;

`endif
