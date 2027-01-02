`default_nettype none
`include "define.sv"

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
    output reg ddr_fault,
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

    // riscv cpuの入手力信号を生成するための制御信号
    wire cpu_reset = reset || !ddr_ready;
    wire imem_reset, imem_jump, imem_stall;
    wire [31:0] imem_pc, inst_de;
    wire dmem_load, dmem_store, dmem_atomic_read, dmem_atomic_write;
    wire [31:0] dmem_addr, dmem_write_data, dmem_atomic_addr, dmem_atomic_data;
    wire [3:0] dmem_write_mask;
    reg [31:0] ram_data;
    wire [31:0] mem_out = ram_data;
    wire mmio_valid, mmio_write;
    reg mmio_ready, mmio_error;
    wire [31:0] mmio_addr, mmio_wdata;
    reg [31:0] mmio_rdata;
    wire [3:0] mmio_wstrb;

    typedef enum logic [1:0] {DATA_ACCESS, FETCH, STEP, FAULT} state_t;
    state_t state;
    wire clock_enable = state == STEP && !cpu_reset;  // STEPの間だけCPUのパイプライン更新を許可する。 クロック自体は停止しない。
    // CPUコアとタイマーの間のMMIO・割り込み信号。
    wire timer_pending, timer_write;
    wire [31:0] timer_addr, timer_wdata, timer_read_word;

    clint clint_0 (
        .clk(clk), .reset(cpu_reset), .run(clock_enable),
        .req_write(timer_write), .req_addr(timer_addr), .req_wdata(timer_wdata),
        .req_rdata(timer_read_word), .timer_pending(timer_pending)
    );

    riscv #(.AXI_MMIO(AXI_MMIO)) riscv_0 (.reset(cpu_reset), .*);

    wire atomic_access = dmem_atomic_read || dmem_atomic_write;
    wire [31:0] data_word_addr = atomic_access ? dmem_atomic_addr : dmem_addr;
    wire [31:0] data_addr = {data_word_addr[29:0], 2'b00};

    wire data_read = dmem_load || dmem_atomic_read;     // read
    wire data_write = dmem_store || dmem_atomic_write;  // write
    
    wire fetch_enable = imem_reset || !imem_stall;
    wire fetch_nop = imem_reset || imem_jump || imem_pc[1:0] != 0;
    
    wire fetch_bram = imem_pc < INST_BYTE_END;   // アドレスの境界チェック
    wire data_bram = data_addr < DATA_BYTE_END;  // アドレスの境界チェック

    wire [31:0] bram_inst, bram_data;
    reg use_bram_inst, use_bram_data, data_result_ready;
    reg [31:0] axi_inst;
    assign inst_de = use_bram_inst ? bram_inst : axi_inst;

    mem #(.MEM_FILE(MEM_FILE)) mem0 (
        .clk(clk),
        .inst_enable(clock_enable && fetch_enable && !fetch_nop && fetch_bram),
        .inst_nop(1'b0),
        .inst_address(imem_pc[inst_addr_width+1:2]),
        .inst(bram_inst),
        .data_read_enable(!cpu_reset && state == DATA_ACCESS && data_bram && data_read),
        .data_write_enable(!cpu_reset && state == DATA_ACCESS && data_bram && data_write),
        .data_address(data_word_addr[inst_addr_width-1:0]),
        .data_write(dmem_atomic_write ? dmem_atomic_data : dmem_write_data),
        .data_mask(dmem_atomic_write ? 4'b1111 : dmem_write_mask),
        .data_read(bram_data)
    );

    wire bus_ready, bus_error;
    wire [31:0] bus_rdata;
    wire access_mmio = state == DATA_ACCESS && !data_read && !data_write && mmio_valid;
    wire access_ddr = state == DATA_ACCESS && (data_read || data_write) &&
                      data_addr >= DDR_BASE && data_addr < DDR_END;
    wire fetch_ddr = state == FETCH && fetch_enable && !fetch_nop &&
                     imem_pc >= DDR_BASE && imem_pc < DDR_END;
    reg [31:0] next_inst, next_data;

    // データを先に処理し、必要な命令を取得してからパイプラインを1クロック進めます。
    always_ff @(posedge clk) begin
        if (cpu_reset) begin
            state <= DATA_ACCESS;
            use_bram_inst <= 0;
            use_bram_data <= 0;
            data_result_ready <= 0;
            axi_inst <= 32'h13;
            next_inst <= 32'h13;
            ram_data <= 0;
            next_data <= 0;
            mmio_ready <= 0;
            mmio_error <= 0;
            mmio_rdata <= 0;
            ddr_fault <= 0;
        end else begin
            case (state)
                DATA_ACCESS: begin  // データのLoad（DDR → CPU）、Store（CPU → DDR）。BRAMやMMIOへのアクセスも処理する
                    use_bram_data <= data_bram && data_read;
                    data_result_ready <= data_read;
                    if (access_ddr) begin     // DDRのLoad/Storeを処理する。
                        if (bus_ready) begin // DDRアクセスが完了したら、次の命令を取得するためにFETCH状態に遷移する
                            if (bus_error) begin
                                ddr_fault <= 1;
                                state <= FAULT;
                            end else begin
                                if (data_read) next_data <= bus_rdata;   // Loadの場合だけAXI読み出し結果を保存する。
                                state <= FETCH;
                            end
                        end
                    end else if (access_mmio) begin
                        if (bus_ready) begin
                            mmio_ready <= 1;
                            mmio_error <= bus_error;
                            mmio_rdata <= bus_rdata;
                            state <= STEP;
                        end
                    end else state <= FETCH;
                end
                FETCH: begin    // 	Instruction Fetch（DDRからの命令取得）
                    if (fetch_ddr) begin // DDRから命令を取得する場合、AXI変換回路の応答を待つ
                        if (bus_ready) begin
                            if (bus_error) begin
                                ddr_fault <= 1;
                                state <= FAULT;
                            end else begin
                                next_inst <= bus_rdata;
                                state <= STEP;
                            end
                        end
                    end else begin
                        next_inst <= 32'h13;
                        state <= STEP;
                    end
                end
                STEP: begin    // CPUのパイプラインを1クロック進める
                    if (fetch_enable) begin
                        use_bram_inst <= !fetch_nop && fetch_bram;
                        axi_inst <= fetch_nop ? 32'h13 : next_inst;
                    end
                    if (data_result_ready) ram_data <= use_bram_data ? bram_data : next_data;
                    mmio_ready <= 0;
                    state <= DATA_ACCESS;
                end
                FAULT: ; // DDRのAXIエラーで停止し、リセットで再試行します。
            endcase
        end
    end

    axi_mmio axi_0 (
        .clk(clk),
        .reset(cpu_reset),

        // CPU（riscv_0）からAXI変換回路（axi_0）への入力：アクセス要求
        .req_valid(access_mmio || access_ddr || fetch_ddr),                               // CPU → AXI変換回路：要求が有効
        .req_write(access_mmio ? mmio_write : (access_ddr && data_write)),                // CPU → AXI変換回路：1：書き込み、0：読み出し
        .req_addr(access_mmio ? mmio_addr : (fetch_ddr ? imem_pc : data_addr)),           // CPU → AXI変換回路：アクセス先のバイトアドレス
        .req_wdata(access_mmio ? mmio_wdata : (dmem_atomic_write ? dmem_atomic_data : dmem_write_data)),// CPU → AXI変換回路：書き込みデータ
        .req_wstrb(access_mmio ? mmio_wstrb : (dmem_atomic_write ? 4'b1111 : dmem_write_mask)),         // CPU → AXI変換回路：書き込むバイトの選択      

        // AXI変換回路（axi_0）からCPU（riscv_0）への出力：アクセス結果
        .req_ready(bus_ready),      // AXI変換回路 → CPU：アクセス処理完了
        .req_error(bus_error),      // AXI変換回路 → CPU：エラーの有無（req_readyが1のとき有効）
        .req_rdata(bus_rdata),      // AXI変換回路 → CPU：読み出し結果（req_readyが1のとき有効）

        // AXIスレーブ（UART IPなど）との接続。途中にAXI Interconnectを接続します。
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
