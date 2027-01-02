`default_nettype none

module top #(
    parameter IMEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/code.hex",
    parameter DMEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/data.hex",
    parameter AXI_MMIO = 1'b1
) (
    // Clock
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME clk, ASSOCIATED_BUSIF m_axi, ASSOCIATED_RESET reset" *)
    input wire clk,

    // Reset
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 reset RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME reset, POLARITY ACTIVE_HIGH" *)
    input wire reset,

    output wire uart_en,
    output wire [7:0] uart_tx_data,

    // AXI Write Address Channel
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi AWADDR" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi, PROTOCOL AXI4LITE, ADDR_WIDTH 32, DATA_WIDTH 32, READ_WRITE_MODE READ_WRITE" *)
    output wire [31:0] m_axi_awaddr,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi AWPROT" *)
    output wire [2:0] m_axi_awprot,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi AWVALID" *)
    output wire m_axi_awvalid,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi AWREADY" *)
    input wire m_axi_awready,

    // AXI Write Data Channel
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi WDATA" *)
    output wire [31:0] m_axi_wdata,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi WSTRB" *)
    output wire [3:0] m_axi_wstrb,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi WVALID" *)
    output wire m_axi_wvalid,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi WREADY" *)
    input wire m_axi_wready,

    // AXI Write Response Channel
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi BRESP" *)
    input wire [1:0] m_axi_bresp,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi BVALID" *)
    input wire m_axi_bvalid,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi BREADY" *)
    output wire m_axi_bready,

    // AXI Read Address Channel
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi ARADDR" *)
    output wire [31:0] m_axi_araddr,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi ARPROT" *)
    output wire [2:0] m_axi_arprot,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi ARVALID" *)
    output wire m_axi_arvalid,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi ARREADY" *)
    input wire m_axi_arready,

    // AXI Read Data Channel
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi RDATA" *)
    input wire [31:0] m_axi_rdata,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi RRESP" *)
    input wire [1:0] m_axi_rresp,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi RVALID" *)
    input wire m_axi_rvalid,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 m_axi RREADY" *)
    output wire m_axi_rready
);

    // CPUとメモリの間の要求・応答信号です。
    wire imem_reset;
    wire imem_interrupt;
    wire imem_jump;
    wire imem_stall;
    wire [31:0] imem_pc;
    wire [31:0] imem_inst;
    wire dmem_store;
    wire dmem_load;
    wire [31:0] dmem_addr;
    wire [3:0] dmem_write_mask;
    wire [31:0] dmem_write_data;
    wire [31:0] dmem_read_data;

    wire mmio_valid, mmio_write, mmio_ready, mmio_error;
    wire [31:0] mmio_addr, mmio_wdata, mmio_rdata;
    wire [3:0] mmio_wstrb;

    // CPUコアとタイマーの間のMMIO・割り込み信号。
    wire timer_pending, timer_write;
    wire [31:0] timer_addr, timer_wdata, timer_read_word;

    clint clint_0 (
        .clk(clk), .reset(reset), .run(1'b1),
        .req_write(timer_write), .req_addr(timer_addr), .req_wdata(timer_wdata),
        .req_rdata(timer_read_word), .timer_pending(timer_pending)
    );

    riscv #(.AXI_MMIO(AXI_MMIO)) riscv_0 (
        .timer_pending(timer_pending),
        .timer_write(timer_write),
        .timer_addr(timer_addr),
        .timer_wdata(timer_wdata),
        .timer_read_word(timer_read_word),
        .mmio_valid(mmio_valid),
        .mmio_write(mmio_write),
        .mmio_addr(mmio_addr),
        .mmio_wdata(mmio_wdata),
        .mmio_wstrb(mmio_wstrb),
        .mmio_ready(mmio_ready),
        .mmio_error(mmio_error),
        .mmio_rdata(mmio_rdata),
        .clk(clk),
        .reset(reset),
        .uart_en(uart_en),
        .uart_tx_data(uart_tx_data),
        .imem_reset(imem_reset),
        .imem_interrupt(imem_interrupt),
        .imem_jump(imem_jump),
        .imem_stall(imem_stall),
        .imem_pc(imem_pc),
        .imem_inst(imem_inst),
        .dmem_store(dmem_store),
        .dmem_load(dmem_load),
        .dmem_addr(dmem_addr),
        .dmem_write_mask(dmem_write_mask),
        .dmem_write_data(dmem_write_data),
        .dmem_read_data(dmem_read_data)
    );

    imem #(.MEM_FILE(IMEM_FILE)) imem_0 (
        .clk(clk),
        .reset(imem_reset),
        .is_interrupt(imem_interrupt),
        .is_jump(imem_jump),
        .is_stoll(imem_stall),
        .pc(imem_pc),
        .inst(imem_inst)
    );

    dmem #(.MEM_FILE(DMEM_FILE)) dmem_0 (
        .clk(clk),
        .is_store(dmem_store),
        .is_load(dmem_load),
        .mem_addr(dmem_addr),
        .wmem(dmem_write_mask),
        .store_data(dmem_write_data),
        .load_data(dmem_read_data)
    );
    axi_mmio axi_0 (
        .clk(clk),
        .reset(reset),
        .req_valid(mmio_valid),
        .req_write(mmio_write),
        .req_addr(mmio_addr),
        .req_wdata(mmio_wdata),
        .req_wstrb(mmio_wstrb),
        .req_ready(mmio_ready),
        .req_error(mmio_error),
        .req_rdata(mmio_rdata),
        .m_axi_awaddr(m_axi_awaddr),
        .m_axi_awprot(m_axi_awprot),
        .m_axi_awvalid(m_axi_awvalid),
        .m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata),
        .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_bresp(m_axi_bresp),
        .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arprot(m_axi_arprot),
        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(m_axi_rresp),
        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready)
    );
endmodule
