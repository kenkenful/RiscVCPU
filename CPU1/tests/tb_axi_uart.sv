`timescale 1ns/1ps
`default_nettype none

// UART Liteのレジスタモデル。AW/Wの受理を独立に遅らせ、FIFO満杯も再現します。
module tb_axi_uart;
    reg clk = 0, reset = 1;
    wire uart_en, trap;
    wire [7:0] uart_tx_data;
    wire [3:0] trap_cause;
    wire [31:0] m_axi_awaddr, m_axi_wdata, m_axi_araddr;
    wire [3:0] m_axi_wstrb;
    wire [2:0] m_axi_awprot, m_axi_arprot;
    wire m_axi_awvalid, m_axi_wvalid, m_axi_bready, m_axi_arvalid, m_axi_rready;
    reg m_axi_bvalid = 0, m_axi_rvalid = 0;
    reg [1:0] m_axi_bresp = 0, m_axi_rresp = 0;
    reg [31:0] m_axi_rdata = 0;
    reg have_aw = 0, have_w = 0, read_pending = 0;
    reg [31:0] saved_addr, saved_data;
    reg [3:0] saved_strb;
    reg [7:0] expected [0:3];
    integer cycle = 0, chars = 0, cooldown = 0, polls = 0;
    localparam RAM_BYTES = 1024;
    localparam STACK_BOTTOM = 768;
    integer min_sp = RAM_BYTES;
    reg stack_active = 0;
    integer end_pc, error_mode = 0, end_count = 0;
    string hex_path;
    reg prev_aw_wait = 0, prev_w_wait = 0, prev_ar_wait = 0, prev_cpu_wait = 0;
    reg [31:0] prev_awaddr, prev_wdata, prev_araddr, prev_pc;
    reg [3:0] prev_wstrb;
    wire m_axi_awready = !reset && !have_aw && cycle % 7 == 0;
    wire m_axi_wready = !reset && !have_w && cycle % 5 == 0;
    wire m_axi_arready = !reset && !read_pending && !m_axi_rvalid && cycle % 4 == 0;
    top #(.MEM_FILE("")) dut (.*);
    always #5 clk = ~clk;

    initial begin
        expected[0] = "8"; expected[1] = "9"; expected[2] = 13; expected[3] = 10;
        if (!$value$plusargs("HEX=%s", hex_path) || !$value$plusargs("END=%h", end_pc))
            $fatal(1, "missing program arguments");
        if ($value$plusargs("ERROR=%d", error_mode)) begin end
        $readmemh(hex_path, dut.riscv_0.mem, 0, RAM_BYTES / 4 - 1);
        repeat (3) @(negedge clk);
        reset = 0;
    end

    always @(posedge clk) if (!reset) begin
        cycle = cycle + 1;
        // 起動コードでspを設定した後、予約した256バイトの範囲を監視します。
        if (dut.riscv_0.regfile[2] === RAM_BYTES) stack_active = 1;
        if (stack_active) begin
            if ($isunknown(dut.riscv_0.regfile[2]) ||
                dut.riscv_0.regfile[2] < STACK_BOTTOM || dut.riscv_0.regfile[2] > RAM_BYTES)
                $fatal(1, "stack overflow sp=%h", dut.riscv_0.regfile[2]);
            if (dut.riscv_0.regfile[2] < min_sp) min_sp = dut.riscv_0.regfile[2];
            // このデモのRAM書き込みはすべてスタック内で行われます。
            if (dut.riscv_0.is_store && !dut.riscv_0.mmio_access &&
                (dut.riscv_0.alu_out < STACK_BOTTOM || dut.riscv_0.alu_out >= RAM_BYTES))
                $fatal(1, "RAM write outside stack addr=%h", dut.riscv_0.alu_out);
        end
        if (cycle > 200000) $fatal(1, "timeout pc=%h", dut.riscv_0.pc);
        if (uart_en) $fatal(1, "legacy UART must be disabled");
        if (prev_aw_wait && (!m_axi_awvalid || m_axi_awaddr !== prev_awaddr))
            $fatal(1, "AW changed while stalled");
        if (prev_w_wait && (!m_axi_wvalid || m_axi_wdata !== prev_wdata ||
                            m_axi_wstrb !== prev_wstrb)) $fatal(1, "W changed while stalled");
        if (prev_ar_wait && (!m_axi_arvalid || m_axi_araddr !== prev_araddr))
            $fatal(1, "AR changed while stalled");
        if (prev_cpu_wait && dut.riscv_0.pc !== prev_pc) $fatal(1, "PC advanced while waiting");
        prev_aw_wait <= m_axi_awvalid && !m_axi_awready;
        prev_w_wait <= m_axi_wvalid && !m_axi_wready;
        prev_ar_wait <= m_axi_arvalid && !m_axi_arready;
        prev_cpu_wait <= dut.riscv_0.mmio_wait;
        prev_awaddr <= m_axi_awaddr; prev_wdata <= m_axi_wdata;
        prev_wstrb <= m_axi_wstrb; prev_araddr <= m_axi_araddr;
        prev_pc <= dut.riscv_0.pc;
        if (cooldown > 0) cooldown <= cooldown - 1;

        if (m_axi_awvalid && m_axi_awready) begin
            saved_addr <= m_axi_awaddr;
            have_aw <= 1;
        end
        if (m_axi_wvalid && m_axi_wready) begin
            saved_data <= m_axi_wdata;
            saved_strb <= m_axi_wstrb;
            have_w <= 1;
        end
        if (have_aw && have_w && !m_axi_bvalid && cycle % 3 == 0) begin
            if (saved_addr !== 32'h20000004 || saved_strb !== 4'b1111)
                $fatal(1, "bad UART write addr=%h mask=%b", saved_addr, saved_strb);
            m_axi_bvalid <= 1;
            m_axi_bresp <= error_mode == 2 ? 2'b10 : 2'b00;
            if (error_mode != 2) begin
                if (cooldown != 0) $fatal(1, "write to full FIFO");
                if (chars >= 4 || saved_data[7:0] !== expected[chars])
                    $fatal(1, "UART mismatch index=%d data=%h", chars, saved_data);
                chars <= chars + 1;
                cooldown <= 160;
            end
        end
        if (m_axi_bvalid && m_axi_bready) begin
            m_axi_bvalid <= 0;
            have_aw <= 0; have_w <= 0;
        end
        if (m_axi_arvalid && m_axi_arready) begin
            if (m_axi_araddr !== 32'h20000008) $fatal(1, "bad status address");
            polls <= polls + 1;
            m_axi_rdata <= cooldown > 0 ? 32'h8 : 32'h4;
            m_axi_rresp <= error_mode == 1 ? 2'b11 : 2'b00;
            read_pending <= 1;
        end
        if (read_pending && cycle % 11 == 0) begin
            read_pending <= 0;
            m_axi_rvalid <= 1;
        end
        if (m_axi_rvalid && m_axi_rready) m_axi_rvalid <= 0;
        if (trap) begin
            if (error_mode == 0 || trap_cause !== (error_mode == 1 ? 4'd5 : 4'd7))
                $fatal(1, "unexpected trap=%d", trap_cause);
            $display("PASS AXI error mode=%0d cause=%0d", error_mode, trap_cause);
            $finish;
        end
        if (dut.riscv_0.pc == end_pc) begin
            end_count <= end_count + 1;
            if (end_count == 10) begin
                if (error_mode != 0 || chars != 4 || polls <= 4)
                    $fatal(1, "missing output or FIFO polling chars=%d polls=%d", chars, polls);
                if (!stack_active || dut.riscv_0.regfile[2] !== RAM_BYTES)
                    $fatal(1, "stack was not restored");
                $display("PASS AXI UART Fibonacci: 89 CR LF, polls=%0d cycles=%0d, stack=%0d/256 bytes",
                         polls, cycle, RAM_BYTES - min_sp);
                $finish;
            end
        end
    end
endmodule
