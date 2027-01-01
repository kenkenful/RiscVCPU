`default_nettype none

module top #(
    parameter MEM_FILE = "boot.hex",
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

    input wire ddr_ready,
    (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 uart_irq INTERRUPT" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME uart_irq, SENSITIVITY EDGE_RISING" *)
    input wire uart_irq,
    output wire ddr_fault,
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

    wire cache_invalidate;
    wire cpu_reset = reset || !ddr_ready;
    wire mmio_valid, mmio_write, mmio_ready, mmio_error;
    wire [31:0] mmio_addr, mmio_wdata, mmio_rdata;
    wire [3:0] mmio_wstrb;
    wire plic_irq, plic_ready, cache_ready, cache_error;
    wire [31:0] plic_rdata, cache_rdata;
    wire plic_select;
    wire clint_timer_pending, clint_software_pending, clint_ready, clint_select;
    wire [31:0] clint_rdata;
    assign mmio_ready = clint_select ? clint_ready : plic_select ? plic_ready : cache_ready;
    assign mmio_error = !clint_select && !plic_select && cache_error;
    assign mmio_rdata = clint_select ? clint_rdata : plic_select ? plic_rdata : cache_rdata;
    wire ram_en;
    wire [11:0] ram_addr;
    wire [31:0] ram_wdata, ram_read;
    wire [3:0] ram_wstrb;

    mem #(.MEM_FILE(MEM_FILE)) mem0 (
        .clk(clk), .en(ram_en), .addr(ram_addr),
        .wdata(ram_wdata), .wstrb(ram_wstrb), .rdata(ram_read)
    );

    riscv #(.AXI_MMIO(AXI_MMIO)) riscv_0 (
        .clk(clk), .reset(cpu_reset), .ddr_fault(ddr_fault), .cache_invalidate(cache_invalidate),
        .external_irq_pending(plic_irq),
        .timer_pending(clint_timer_pending), .software_pending(clint_software_pending),
        .uart_en(uart_en), .uart_tx_data(uart_tx_data),
        .mmio_valid(mmio_valid), .mmio_write(mmio_write),
        .mmio_addr(mmio_addr), .mmio_wdata(mmio_wdata), .mmio_wstrb(mmio_wstrb),
        .mmio_plic(plic_select),
        .mmio_clint(clint_select),
        .mmio_ready(mmio_ready), .mmio_error(mmio_error), .mmio_rdata(mmio_rdata),
        .ram_en(ram_en), .ram_addr(ram_addr), .ram_wdata(ram_wdata),
        .ram_wstrb(ram_wstrb), .ram_read(ram_read)
    );

    wire bus_valid, bus_write, bus_ready, bus_error;
    wire [31:0] bus_addr, bus_wdata, bus_rdata;
    wire [3:0] bus_wstrb;

    clint clint_0 (
        .clk(clk), .reset(cpu_reset), .run(!ddr_fault),
        .timer_pending(clint_timer_pending), .software_pending(clint_software_pending),
        .req_valid(mmio_valid && clint_select), .req_write(mmio_write),
        .req_addr(mmio_addr), .req_wdata(mmio_wdata),
        .req_ready(clint_ready), .req_rdata(clint_rdata)
    );

    plic plic_0 (
        .clk(clk), .reset(cpu_reset), .uart_irq(uart_irq), .external_irq(plic_irq),
        .req_valid(mmio_valid && plic_select), .req_write(mmio_write),
        .req_addr(mmio_addr), .req_wdata(mmio_wdata),
        .req_ready(plic_ready), .req_rdata(plic_rdata)
    );

    ddr_cache cache_0 (
        .clk(clk), .reset(cpu_reset), .invalidate(cache_invalidate),
        .req_valid(mmio_valid && !plic_select && !clint_select),
        .req_write(mmio_write), .req_addr(mmio_addr),
        .req_wdata(mmio_wdata), .req_wstrb(mmio_wstrb), .req_ready(cache_ready),
        .req_error(cache_error), .req_rdata(cache_rdata),
        .bus_valid(bus_valid), .bus_write(bus_write), .bus_addr(bus_addr),
        .bus_wdata(bus_wdata), .bus_wstrb(bus_wstrb), .bus_ready(bus_ready),
        .bus_error(bus_error), .bus_rdata(bus_rdata)
    );

    axi_mmio axi_0 (
        .clk(clk),                      // 外部 → AXI変換回路：クロック
        .reset(cpu_reset),                  // 外部 → AXI変換回路：High有効リセット

        // CPU（riscv_0）からAXI変換回路（axi_0）への入力：アクセス要求
        .req_valid(bus_valid),  // CPU → AXI変換回路：要求が有効
        .req_write(bus_write),  // CPU → AXI変換回路：1：書き込み、0：読み出し
        .req_addr(bus_addr),  // CPU → AXI変換回路：アクセス先のバイトアドレス
        .req_wdata(bus_wdata),  // CPU → AXI変換回路：書き込みデータ
        .req_wstrb(bus_wstrb),  // CPU → AXI変換回路：書き込むバイトの選択

        // AXI変換回路（axi_0）からCPU（riscv_0）への出力：アクセス結果
        .req_ready(bus_ready),  // AXI変換回路 → CPU：アクセス処理完了
        .req_error(bus_error),  // AXI変換回路 → CPU：エラーの有無（req_readyが1のとき有効）
        .req_rdata(bus_rdata),  // AXI変換回路 → CPU：読み出し結果（req_readyが1のとき有効）

        // AXIスレーブ（UART IPなど）との接続。途中にAXI Interconnectを接続します。
        .m_axi_awaddr(m_axi_awaddr),  // AXI変換回路 → AXIスレーブ：書き込みアドレス
        .m_axi_awprot(m_axi_awprot),  // AXI変換回路 → AXIスレーブ：書き込み保護属性
        .m_axi_awvalid(m_axi_awvalid),  // AXI変換回路 → AXIスレーブ：書き込みアドレスが有効
        .m_axi_awready(m_axi_awready),  // AXIスレーブ → AXI変換回路：書き込みアドレスを受け取り可能
        .m_axi_wdata(m_axi_wdata),  // AXI変換回路 → AXIスレーブ：書き込みデータ
        .m_axi_wstrb(m_axi_wstrb),  // AXI変換回路 → AXIスレーブ：書き込むバイトの選択
        .m_axi_wvalid(m_axi_wvalid),  // AXI変換回路 → AXIスレーブ：書き込みデータが有効
        .m_axi_wready(m_axi_wready),  // AXIスレーブ → AXI変換回路：書き込みデータを受け取り可能
        .m_axi_bresp(m_axi_bresp),  // AXIスレーブ → AXI変換回路：書き込み応答コード
        .m_axi_bvalid(m_axi_bvalid),  // AXIスレーブ → AXI変換回路：書き込み応答が有効
        .m_axi_bready(m_axi_bready),  // AXI変換回路 → AXIスレーブ：書き込み応答を受け取り可能
        .m_axi_araddr(m_axi_araddr),  // AXI変換回路 → AXIスレーブ：読み出しアドレス
        .m_axi_arprot(m_axi_arprot),  // AXI変換回路 → AXIスレーブ：読み出し保護属性
        .m_axi_arvalid(m_axi_arvalid),  // AXI変換回路 → AXIスレーブ：読み出しアドレスが有効
        .m_axi_arready(m_axi_arready),  // AXIスレーブ → AXI変換回路：読み出しアドレスを受け取り可能
        .m_axi_rdata(m_axi_rdata),  // AXIスレーブ → AXI変換回路：読み出しデータ
        .m_axi_rresp(m_axi_rresp),  // AXIスレーブ → AXI変換回路：読み出し応答コード
        .m_axi_rvalid(m_axi_rvalid),  // AXIスレーブ → AXI変換回路：読み出し応答が有効
        .m_axi_rready(m_axi_rready)  // AXI変換回路 → AXIスレーブ：読み出し応答を受け取り可能
    );
endmodule
