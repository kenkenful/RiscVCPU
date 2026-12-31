`timescale 1ns/1ps

module tb_axi_mmio;
    reg [31:0] mmio_base = 32'h40600000;
    reg clk = 0, reset = 1;
    always #5 clk = ~clk;

    wire uart_en;
    wire [7:0] uart_tx_data;
    wire [31:0] m_axi_awaddr, m_axi_wdata, m_axi_araddr;
    wire [2:0] m_axi_awprot, m_axi_arprot;
    wire [3:0] m_axi_wstrb;
    wire m_axi_awvalid, m_axi_wvalid, m_axi_bready, m_axi_arvalid, m_axi_rready;
    wire m_axi_awready, m_axi_wready, m_axi_arready;
    reg m_axi_bvalid, m_axi_rvalid;
    reg [1:0] m_axi_bresp, m_axi_rresp;
    reg [31:0] m_axi_rdata;

`ifdef AXI_MEMORY
    wire bus_fault;
    wire [31:0] bus_fault_addr;
    wire [1:0] bus_fault_resp;
    reg [31:0] program_words [0:127];
    top #(.RESET_VECTOR(0)) dut (.*);
    `define CORE dut.riscv_0.core
    `define IMEM program_words
`else
    `define CORE dut.riscv_0
    `ifdef UNIFIED_MEMORY
        `define IMEM dut.mem0.mem
        `define MEM_PARAMS .MEM_FILE("")
    `else
        `define IMEM dut.imem_0.mem
        `define MEM_PARAMS .IMEM_FILE(""), .DMEM_FILE("")
    `endif
    `ifndef CSR_EXCEPTIONS
        wire trap;
        wire [3:0] trap_cause;
    `endif
    top #(`MEM_PARAMS) dut (.*);
`endif

    integer mode, cycle, reads, writes;
    integer read_delay, write_delay;
    reg have_ar, have_aw, have_w;
    reg [31:0] araddr, awaddr, wdata;
    reg [3:0] wstrb;
    reg ar_stalled, aw_stalled, w_stalled, hold_pc, hold_div;
    integer divide_starts;
    reg [31:0] prev_araddr, prev_awaddr, prev_wdata, prev_pc;
    reg [3:0] prev_wstrb;

    assign m_axi_awready = !reset && !have_aw && !m_axi_bvalid && cycle % 7 == 1;
    assign m_axi_wready = !reset && !have_w && !m_axi_bvalid && cycle % 5 == 2;
    assign m_axi_arready = !reset && !have_ar && !m_axi_rvalid && cycle % 3 == 0;

    always @(posedge clk) begin
        if (reset) begin
            cycle <= 0;
            reads <= 0;
            writes <= 0;
            have_ar <= 0;
            have_aw <= 0;
            have_w <= 0;
            m_axi_bvalid <= 0;
            m_axi_rvalid <= 0;
            read_delay <= 0;
            write_delay <= 0;
            ar_stalled <= 0;
            aw_stalled <= 0;
            w_stalled <= 0;
            hold_pc <= 0;
            hold_div <= 0;
            divide_starts <= 0;
        end else begin
            cycle <= cycle + 1;
            if (uart_en !== 0) $fatal(1, "legacy UART active");
            if (hold_pc && `CORE.pc !== prev_pc) $fatal(1, "PC changed while waiting for AXI");
            if (hold_div && `CORE.pc !== prev_pc) $fatal(1, "PC changed during division");
            hold_div <= `CORE.div_wait;
            if (`CORE.divider.start) divide_starts <= divide_starts + 1;
            prev_pc <= `CORE.pc;
`ifdef AXI_MEMORY
            hold_pc <= !`CORE.core_enable;
`else
            hold_pc <= `CORE.mmio_wait;
            if (dut.dmem_load || dut.dmem_store) $fatal(1, "MMIO issued a RAM access");
`endif
            if (ar_stalled && (!m_axi_arvalid || m_axi_araddr !== prev_araddr))
                $fatal(1, "AR changed while stalled");
            if (aw_stalled && (!m_axi_awvalid || m_axi_awaddr !== prev_awaddr))
                $fatal(1, "AW changed while stalled");
            if (w_stalled && (!m_axi_wvalid || m_axi_wdata !== prev_wdata || m_axi_wstrb !== prev_wstrb))
                $fatal(1, "W changed while stalled");
            ar_stalled <= m_axi_arvalid && !m_axi_arready;
            aw_stalled <= m_axi_awvalid && !m_axi_awready;
            w_stalled <= m_axi_wvalid && !m_axi_wready;
            prev_araddr <= m_axi_araddr;
            prev_awaddr <= m_axi_awaddr;
            prev_wdata <= m_axi_wdata;
            prev_wstrb <= m_axi_wstrb;

            if (m_axi_arvalid && m_axi_arready) begin
                have_ar <= 1;
                araddr <= m_axi_araddr;
                read_delay <= 4;
                if (m_axi_araddr >= mmio_base) reads <= reads + 1;
            end
            if (have_ar && read_delay != 0) read_delay <= read_delay - 1;
            if (have_ar && read_delay == 0) begin
                have_ar <= 0;
                m_axi_rvalid <= 1;
                m_axi_rresp <= 0;
                if (araddr == mmio_base + 8) begin
                    m_axi_rdata <= 32'h00008000;
                    if (mode == 1) m_axi_rresp <= 2'b10;
`ifdef AXI_MEMORY
                end else if (araddr < 512 && araddr[1:0] == 0) begin
                    m_axi_rdata <= program_words[araddr >> 2];
`endif
                end else $fatal(1, "unexpected AXI read address %h", araddr);
            end
            if (m_axi_rvalid && m_axi_rready) m_axi_rvalid <= 0;

            if (m_axi_awvalid && m_axi_awready) begin
                awaddr <= m_axi_awaddr;
                have_aw <= 1;
            end
            if (m_axi_wvalid && m_axi_wready) begin
                wdata <= m_axi_wdata;
                wstrb <= m_axi_wstrb;
                have_w <= 1;
            end
            if (have_aw && have_w) begin
                write_delay <= write_delay + 1;
                if (write_delay == 5) begin
                    if (awaddr !== mmio_base + 4) $fatal(1, "wrong write address %h", awaddr);
                    if (writes == 0 && (wstrb !== 4'b1111 || wdata !== 32'h41))
                        $fatal(1, "wrong MMIO word write");
                    if (writes == 1 && (wstrb !== 4'b0100 || wdata !== 32'h00810000))
                        $fatal(1, "wrong byte write or load-use dependency");
                    if (writes > 1) $fatal(1, "duplicate write");
                    writes <= writes + 1;
                    have_aw <= 0;
                    have_w <= 0;
                    write_delay <= 0;
                    m_axi_bvalid <= 1;
                    m_axi_bresp <= mode == 2 ? 2'b11 : 2'b00;
                end
            end
            if (m_axi_bvalid && m_axi_bready) m_axi_bvalid <= 0;
        end
    end

    task automatic run_case(input integer scenario);
        reset = 1;
        mode = scenario;
        repeat (3) @(negedge clk);
        for (integer i = 0; i < 128; i = i + 1) `IMEM[i] = 32'h00000013;
        `IMEM[0] = scenario == 3 ? 32'h0020a2a3 : 32'h0020a223; // sw x2,5(x1) or 4(x1)
        `IMEM[1] = 32'h00908183; // lb x3,9(x1)
        `IMEM[2] = 32'h0221c233; // div x4,x3,x2
        `IMEM[3] = 32'h022262b3; // rem x5,x4,x2
        `IMEM[4] = 32'h08228213; // addi x4,x5,130
        `IMEM[5] = 32'h00408323; // sb x4,6(x1)
        `IMEM[6] = 32'h00100313; // addi x6,x0,1
        `IMEM[7] = 32'h0000006f; // jal x0,0
        `IMEM[64] = 32'h0000006f; // exception handler
        `CORE.regfile[1] = mmio_base;
        `CORE.regfile[2] = 32'h41;
        `CORE.regfile[3] = 32'h1234;
        `CORE.regfile[6] = 0;
`ifdef CSR_EXCEPTIONS
        `CORE.csr_reg.mtvec = 32'h100;
`endif
`ifdef AXI_MEMORY
        `CORE.csr_reg.mtvec = 32'h100;
`endif
        reset = 0;
        repeat (420) @(negedge clk);
        if (scenario == 0) begin
            if (reads !== 1 || writes !== 2 || divide_starts !== 2 ||
                `CORE.regfile[3] !== 32'hffffff80 || `CORE.regfile[5] !== 32'hffffffff ||
                `CORE.regfile[6] !== 1)
                $fatal(1, "MMIO program did not complete, reads=%0d writes=%0d pc=%h",
                       reads, writes, `CORE.pc);
        end else begin
            if (reads !== (scenario == 1 ? 1 : 0) || writes !== (scenario == 3 ? 0 : 1) ||
                `CORE.regfile[3] !== 32'h1234 || `CORE.regfile[6] !== 0)
                $fatal(1, "fault side effects, mode=%0d reads=%0d writes=%0d", scenario, reads, writes);
`ifdef AXI_MEMORY
            if (scenario == 3) begin
                if (bus_fault || `CORE.csr_reg.mcause.exception_code !== 6)
                    $fatal(1, "misaligned store did not raise exception");
            end else if (!bus_fault || bus_fault_addr !== mmio_base + (scenario == 1 ? 8 : 4) ||
                         bus_fault_resp !== (scenario == 1 ? 2'b10 : 2'b11))
                $fatal(1, "wrong AXI bus fault");
`elsif CSR_EXCEPTIONS
            if (`CORE.csr_reg.mcause.exception_code !== (scenario == 1 ? 5 : scenario == 2 ? 7 : 6))
                $fatal(1, "wrong CSR exception code");
`else
            if (!trap || trap_cause !== (scenario == 1 ? 5 : scenario == 2 ? 7 : 6))
                $fatal(1, "wrong trap cause");
`endif
        end
    endtask

    initial begin
        for (integer scenario = 0; scenario < 4; scenario = scenario + 1) run_case(scenario);
`ifdef CPU13
        mmio_base = 32'h44a0_0000;
        for (integer scenario = 0; scenario < 4; scenario = scenario + 1) run_case(scenario);
        $display("PASS AXI Quad SPI MMIO window at 0x44a00000");
`endif
        // Cancel an in-flight division and run a different instruction at reset PC.
        reset = 1;
        repeat (3) @(negedge clk);
        `IMEM[0] = 32'h0220c233; // div x4,x1,x2
        `IMEM[1] = 32'h0000006f;
        `CORE.regfile[1] = 84;
        `CORE.regfile[2] = 2;
        `CORE.regfile[4] = 0;
        reset = 0;
        begin : wait_for_division
            repeat (120) begin
                @(negedge clk);
                if (`CORE.div_busy) disable wait_for_division;
            end
            $fatal(1, "divider did not start");
        end
        reset = 1;
        repeat (3) @(negedge clk);
        `IMEM[0] = 32'h00700213; // addi x4,x0,7
        reset = 0;
        repeat (120) @(negedge clk);
        if (`CORE.regfile[4] !== 7 || `CORE.div_busy || divide_starts !== 0)
            $fatal(1, "reset did not cancel division");
        $display("PASS AXI4-Lite MMIO and multicycle division");
        $finish;
    end
endmodule
