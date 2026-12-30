`ifndef CPU15_DEFINE_SV
`define CPU15_DEFINE_SV

localparam [31:0] DDR_BASE = 32'h2002_0000;
localparam [31:0] DDR_END  = 32'h2003_0000;

parameter USER_MODE       = 2'b00;
parameter MACHINE_MODE    = 2'b11;

localparam [31:0] UART_MMIO_BASE = 32'h2000_0000;
localparam [31:0] SPI_MMIO_BASE = 32'h2001_0000;
localparam [31:0] AXI_MMIO_MASK = 32'hffff_0000;
parameter UART_TX_ADDR      = 32'h20000010;
parameter MTIME_ADDR        = 32'h20000020;
parameter MTIMECMP_ADDR     = 32'h20000040;

// csr register
parameter MSTATUS_ADDR   = 12'h300;
parameter MIE_ADDR       = 12'h304;
parameter MTVEC_ADDR     = 12'h305;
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

typedef struct packed{
  bit[18:0]   reserve0;   // 13-31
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

typedef struct packed {
    mstatus_t mstatus;
    mie_t mie;
    mtvec_t mtvec;
    logic [31:0] mepc;
    mcause_t mcause;
    logic [31:0] mtval;
} csr_reg_t;

`endif
