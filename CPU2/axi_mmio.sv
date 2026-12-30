`default_nettype none

// CPUの要求を1件ずつAXI4-Liteへ送ります。AWとWは独立に完了を管理します。
module axi_mmio (
    input wire clk, reset,
    input wire req_valid, req_write,
    input wire [31:0] req_addr, req_wdata,
    input wire [3:0] req_wstrb,
    output wire req_ready, req_error,
    output reg [31:0] req_rdata,
    output reg [31:0] m_axi_awaddr,
    output wire [2:0] m_axi_awprot,
    output reg m_axi_awvalid,
    input wire m_axi_awready,
    output reg [31:0] m_axi_wdata,
    output reg [3:0] m_axi_wstrb,
    output reg m_axi_wvalid,
    input wire m_axi_wready,
    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready,
    output reg [31:0] m_axi_araddr,
    output wire [2:0] m_axi_arprot,
    output reg m_axi_arvalid,
    input wire m_axi_arready,
    input wire [31:0] m_axi_rdata,
    input wire [1:0] m_axi_rresp,
    input wire m_axi_rvalid,
    output wire m_axi_rready
);
    typedef enum logic [2:0] {IDLE, WRITE, WRITE_REPLY, READ, READ_REPLY, DONE} state_t;
    state_t state;
    reg response_error;
    assign m_axi_awprot = 3'b000;
    assign m_axi_arprot = 3'b000;
    assign m_axi_bready = !reset && state == WRITE_REPLY;
    assign m_axi_rready = !reset && state == READ_REPLY;
    assign req_ready = !reset && state == DONE;
    assign req_error = response_error;

    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            m_axi_awaddr <= 0;
            m_axi_awvalid <= 0;
            m_axi_wdata <= 0;
            m_axi_wstrb <= 0;
            m_axi_wvalid <= 0;
            m_axi_araddr <= 0;
            m_axi_arvalid <= 0;
            req_rdata <= 0;
            response_error <= 0;
        end else begin
            case (state)
                IDLE: if (req_valid) begin
                    response_error <= 0;
                    if (req_write) begin
                        m_axi_awaddr <= req_addr;
                        m_axi_wdata <= req_wdata;
                        m_axi_wstrb <= req_wstrb;
                        m_axi_awvalid <= 1;
                        m_axi_wvalid <= 1;
                        state <= WRITE;
                    end else begin
                        m_axi_araddr <= req_addr;
                        m_axi_arvalid <= 1;
                        state <= READ;
                    end
                end
                WRITE: begin
                    if (m_axi_awready) m_axi_awvalid <= 0;
                    if (m_axi_wready) m_axi_wvalid <= 0;
                    if ((!m_axi_awvalid || m_axi_awready) &&
                        (!m_axi_wvalid || m_axi_wready)) state <= WRITE_REPLY;
                end
                WRITE_REPLY: if (m_axi_bvalid) begin
                    response_error <= m_axi_bresp != 2'b00;
                    state <= DONE;
                end
                READ: if (m_axi_arready) begin
                    m_axi_arvalid <= 0;
                    state <= READ_REPLY;
                end
                READ_REPLY: if (m_axi_rvalid) begin
                    req_rdata <= m_axi_rdata;
                    response_error <= m_axi_rresp != 2'b00;
                    state <= DONE;
                end
                // このクロックでCPUが命令を完了します。次の要求は次周期に受けます。
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
