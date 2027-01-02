`timescale 1ns/1ps

module tb_sv32;
    reg clk = 0, reset = 1;
    always #5 clk = ~clk;

    wire [31:0] araddr, awaddr, wdata;
    wire [3:0] wstrb;
    wire arvalid, awvalid, wvalid, rready, bready;
    reg rvalid = 0, bvalid = 0, have_aw = 0, have_w = 0;
    reg [31:0] rdata, write_addr, write_data;
    reg [3:0] write_strb;
    wire ddr_fault;

    top #(.MEM_FILE(""), .AXI_MMIO(1'b0)) dut (
        .clk(clk), .reset(reset), .ddr_ready(1'b1), .uart_irq(1'b0), .ddr_fault(ddr_fault),
        .m_axi_araddr(araddr), .m_axi_arvalid(arvalid), .m_axi_arready(!rvalid),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready), .m_axi_rresp(2'b00), .m_axi_rdata(rdata),
        .m_axi_awaddr(awaddr), .m_axi_awvalid(awvalid), .m_axi_awready(!have_aw && !bvalid),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wvalid(wvalid),
        .m_axi_wready(!have_w && !bvalid),
        .m_axi_bvalid(bvalid), .m_axi_bready(bready), .m_axi_bresp(2'b00)
    );

    // Root, second-level table, user code and data.
    reg [31:0] ddr [0:5119];
    function automatic integer word_index(input [31:0] addr);
        if (addr < 32'h80000000 || addr >= 32'h80005000)
            $fatal(1, "Unexpected physical DDR address %h", addr);
        return int'(addr[14:2]);
    endfunction

    always @(posedge clk) begin
        if (reset) begin
            rvalid <= 0;
            bvalid <= 0;
            have_aw <= 0;
            have_w <= 0;
        end else begin
            if (rvalid && rready) rvalid <= 0;
            if (arvalid && !rvalid) begin
                rvalid <= 1;
                rdata <= ddr[word_index(araddr)];
            end
            if (bvalid && bready) bvalid <= 0;
            if (awvalid && !have_aw && !bvalid) begin
                have_aw <= 1;
                write_addr <= awaddr;
            end
            if (wvalid && !have_w && !bvalid) begin
                have_w <= 1;
                write_data <= wdata;
                write_strb <= wstrb;
            end
            if (have_aw && have_w) begin
                for (integer lane = 0; lane < 4; lane = lane + 1)
                    if (write_strb[lane])
                        ddr[word_index(write_addr)][8*lane+:8] <= write_data[8*lane+:8];
                have_aw <= 0;
                have_w <= 0;
                bvalid <= 1;
            end
        end
    end

    function automatic [31:0] pte(input [31:0] addr, input [7:0] flags);
        return (addr >> 2) | {24'b0, flags};
    endfunction

    function automatic [31:0] csr_write(input [11:0] csr, input [4:0] rs);
        return {csr, rs, 3'b001, 5'b0, 7'h73};
    endfunction

    localparam [31:0] USER_PC = 32'h01000000, USER_DATA = 32'h01001000;
    localparam [31:0] S_PC = 32'h40000000, S_TRAP = S_PC + 32'h100;
    localparam integer USER_CODE_WORD = 'h800, DATA_WORD = 'hc00;
    localparam integer USER_PT_WORD = 'h400;

    task automatic setup;
        reset = 1;
        repeat (3) @(negedge clk);
        for (integer i = 0; i < 5120; i = i + 1) ddr[i] = 0;
        ddr[4] = pte(32'h80001000, 'h01);
        // Map the S-mode code at a 4 MiB superpage starting in DDR.
        ddr['h100] = pte(32'h80000000, 'h0b);
        ddr[USER_PT_WORD] = pte(32'h80002000, 'h1b);
        ddr[USER_PT_WORD+1] = pte(32'h80003000, 'h17);

        // M-mode sets up delegation, physical entry and MPP=S.
        dut.mem0.mem[0] = csr_write('h302, 1);
        dut.mem0.mem[1] = csr_write('h305, 2);
        dut.mem0.mem[2] = csr_write('h341, 3);
        dut.mem0.mem[3] = csr_write('h300, 4);
        dut.mem0.mem[4] = 32'h30200073;   // mret
        dut.mem0.mem['h60] = 32'h0000006f; // M trap
        // S-mode starts in Bare, then continues at an address mapped by Sv32.
        dut.mem0.mem['h10] = csr_write('h105, 5);
        dut.mem0.mem['h11] = csr_write('h140, 6);
        dut.mem0.mem['h12] = csr_write('h141, 7);
        dut.mem0.mem['h13] = csr_write('h100, 8);
        dut.mem0.mem['h14] = 32'h00048067; // jalr x0, 0(x9)
        // The transition stub stays identity-mapped in BRAM while enabling Sv32.
        dut.mem0.mem['h20] = csr_write('h180, 10);
        dut.mem0.mem['h21] = 32'h12000073; // sfence.vma
        dut.mem0.mem['h22] = 32'h00058067; // jalr x0, 0(x11)
        ddr['h23] = 32'h10200073; // sret
        ddr[0] = pte(0, 'h0b);

        // Exercise A and D updates and translated data round trip.
        ddr[USER_CODE_WORD] = 32'h00d62023;   // sw x13, 0(x12)
        ddr[USER_CODE_WORD+1] = 32'h00062703; // lw x14, 0(x12)
        ddr[USER_CODE_WORD+2] = 32'h00000073; // U-mode ecall
        ddr['h40] = 32'h00062783;    // lw x15, 0(x12) in S-mode with SUM
        ddr['h41] = 32'h00000073;    // S-mode ecall

        dut.riscv_0.regfile[1] = 32'hb100;
        dut.riscv_0.regfile[2] = 'h180;
        dut.riscv_0.regfile[3] = 'h40;
        dut.riscv_0.regfile[4] = 'h800;
        dut.riscv_0.regfile[5] = S_TRAP;
        dut.riscv_0.regfile[6] = 'h1234;
        dut.riscv_0.regfile[7] = USER_PC;
        dut.riscv_0.regfile[8] = 'h40020;
        dut.riscv_0.regfile[9] = 'h80;
        dut.riscv_0.regfile[10] = 32'h80080000;
        dut.riscv_0.regfile[11] = S_PC + 'h8c;
        dut.riscv_0.regfile[12] = USER_DATA;
        dut.riscv_0.regfile[13] = 32'h12345678;
        dut.riscv_0.regfile[14] = 0;
    endtask

    task automatic run_to_machine_trap(input [31:0] expected_scause, expected_sepc, expected_stval);
        begin : wait_for_trap
            reset = 0;
            for (integer timeout = 0; timeout < 2500; timeout = timeout + 1) begin
                @(negedge clk);
                if (ddr_fault) $fatal(1, "Unexpected DDR fault");
                if (dut.riscv_0.pc == 'h180) begin
                    if (dut.riscv_0.curr_cpu_mode !== 3 || dut.riscv_0.csr_reg.mstatus.mpp !== 1 ||
                        dut.riscv_0.csr_reg.mcause !== 9 || dut.riscv_0.csr_reg.mepc !== S_TRAP+4 ||
                        dut.riscv_0.scause !== expected_scause || dut.riscv_0.sepc !== expected_sepc ||
                        dut.riscv_0.stval !== expected_stval || dut.riscv_0.sscratch !== 'h1234)
                        $fatal(1, "Unexpected S/M trap state scause=%h sepc=%h stval=%h",
                               dut.riscv_0.scause, dut.riscv_0.sepc, dut.riscv_0.stval);
                    disable wait_for_trap;
                end
            end
            $fatal(1, "Timed out at PC %h mode=%h", dut.riscv_0.pc, dut.riscv_0.curr_cpu_mode);
        end
    endtask

    initial begin
        setup();
        run_to_machine_trap(8, USER_PC+8, 0);
        if (ddr[DATA_WORD] !== 32'h12345678 || dut.riscv_0.regfile[14] !== 32'h12345678 ||
            dut.riscv_0.regfile[15] !== 32'h12345678 ||
            ddr[USER_PT_WORD][7:6] !== 2'b01 || ddr[USER_PT_WORD+1][7:6] !== 2'b11)
            $fatal(1, "Translated memory access or A/D update failed");

        setup();
        ddr[USER_PT_WORD+1] = pte(32'h80003000, 'h13); // user read-only
        run_to_machine_trap(15, USER_PC, USER_DATA);
        if (ddr[DATA_WORD] !== 0) $fatal(1, "Faulting store modified memory");

        setup();
        ddr[USER_CODE_WORD] = ddr[USER_CODE_WORD+1]; // lw
        ddr[USER_PT_WORD+1] = pte(32'h80003000, 'h07); // supervisor-only
        run_to_machine_trap(13, USER_PC, USER_DATA);

        setup();
        ddr[USER_PT_WORD] = pte(32'h80002000, 'h13); // non-executable
        run_to_machine_trap(12, USER_PC, USER_PC);

        $display("PASS: S/U traps, Sv32 superpage and 4 KiB pages, A/D, load/store/fetch permissions");
        $finish;
    end
endmodule
