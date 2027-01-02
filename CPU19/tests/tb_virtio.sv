`timescale 1ns/1ps

module tb_virtio;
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

    localparam [31:0] QUEUE = 32'h8000_0000;
    localparam [31:0] DISK = 32'h87e0_0000;
    reg [31:0] ddr [0:4607];

    function automatic integer word_index(input [31:0] addr);
        if (addr >= QUEUE && addr < QUEUE + 16384)
            return int'(addr[13:2]);
        if (addr >= DISK && addr < DISK + 2048)
            return 4096 + int'(addr[10:2]);
        $fatal(1, "Unexpected physical DDR address %h", addr);
        return 0;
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

    localparam integer AVAIL = 64, USED = 1024, FINISH = 'h100;

    function automatic [31:0] lw(input [11:0] offset, input [4:0] base, rd);
        return {offset, base, 3'b010, rd, 7'h03};
    endfunction
    function automatic [31:0] sw(input [11:0] offset, input [4:0] base, rs);
        return {offset[11:5], rs, base, 3'b010, offset[4:0], 7'h23};
    endfunction

    task automatic descriptor(input integer index, input [31:0] addr, bytes, flags_next);
        ddr[4*index] = addr;
        ddr[4*index+1] = 0;
        ddr[4*index+2] = bytes;
        ddr[4*index+3] = flags_next;
    endtask

    // 各要求はヘッダ、512バイトのデータ、ステータスへの3記述子。
    task automatic request(input integer id, input [31:0] kind, sector);
        integer head, header, data, status;
        head = id*3;
        header = 'h2000 + id*'h20;
        data = 'h2800 + id*512;
        status = header + 17; // 非ワード境界に置き、バイトストローブも検証。
        ddr[header/4] = kind;
        ddr[header/4+2] = sector;
        ddr[(status & ~3)/4] = 'hdeadbeef;
        descriptor(head, QUEUE+header, 16, ((head+1) << 16) | 1);
        descriptor(head+1, QUEUE+data, 512, ((head+2) << 16) | (kind == 0 ? 3 : 1));
        descriptor(head+2, QUEUE+status, 1, 2);
    endtask

    initial begin
        repeat (3) @(negedge clk);
        for (integer i=0; i<4608; i=i+1) ddr[i] = 0;
        // Sv32の4 MiBページでBRAM、VirtIO窓、ゲストDDRを等価マップする。
        ddr['hc00] = 'h4b;
        ddr['hc40] = 'h040000c7;
        ddr['he00] = 'h200000c7;
        request(0, 0, 1);
        request(1, 1, 2);
        request(2, 0, 2048); // ディスク領域外
        request(3, 4, 0);    // 実装外のコマンド
        ddr[AVAIL] = 'h0004_0001; // avail.idx=4、割り込みは不要
        ddr[AVAIL+1] = 'h0003_0000;
        ddr[AVAIL+2] = 'h0009_0006;
        for (integer i=0; i<128; i=i+1) begin
            ddr[4096+128+i] = 32'hcafe0000+i;
            ddr['ha80+i] = 32'hface0000+i;
        end

        dut.riscv_0.regfile[1] = 32'h1000_1000;
        dut.riscv_0.regfile[2] = 4096;
        dut.riscv_0.regfile[3] = 16;
        dut.riscv_0.regfile[4] = QUEUE >> 12;
        dut.riscv_0.regfile[5] = 7; // ACK | DRIVER | DRIVER_OK
        dut.riscv_0.regfile[6] = QUEUE + 'h2800;
        dut.riscv_0.regfile[7] = QUEUE + 'h1000;
        dut.riscv_0.regfile[8] = 'h800; // mstatus.MPP=S
        dut.riscv_0.regfile[9] = 'h10;
        dut.riscv_0.regfile[19] = 32'h8008_0003;
        dut.mem0.mem[0] = 32'h30041073; // csrw mstatus,x8
        dut.mem0.mem[1] = 32'h34149073; // csrw mepc,x9
        dut.mem0.mem[2] = 32'h30200073; // mret
        dut.mem0.mem[4] = 32'h18099073; // csrw satp,x19
        dut.mem0.mem[5] = 32'h12000073; // sfence.vma
        dut.mem0.mem[6] = lw('h0, 1, 10);
        dut.mem0.mem[7] = lw('h4, 1, 11);
        dut.mem0.mem[8] = lw('h8, 1, 12);
        dut.mem0.mem[9] = lw('h100, 1, 13);
        dut.mem0.mem[10] = lw('h104, 1, 14);
        dut.mem0.mem[11] = sw('h70, 1, 0);
        dut.mem0.mem[12] = sw('h28, 1, 2);
        dut.mem0.mem[13] = sw('h30, 1, 0);
        dut.mem0.mem[14] = sw('h38, 1, 3);
        dut.mem0.mem[15] = sw('h40, 1, 4);
        dut.mem0.mem[16] = sw('h70, 1, 5);
        dut.mem0.mem[17] = lw(0, 6, 15); // DMA前のバッファをキャッシュに入れる。
        dut.mem0.mem[18] = lw(0, 7, 16); // 同じくused.idxの旧値。
        dut.mem0.mem[19] = sw('h50, 1, 0);
        dut.mem0.mem[20] = lw(0, 6, 17);
        dut.mem0.mem[21] = lw(0, 7, 18);
        dut.mem0.mem[22] = 32'h0a80006f; // jal x0, FINISH
        dut.mem0.mem[FINISH/4] = 32'h0000006f;
        reset = 0;

        for (integer cycle=0; cycle<12000 && dut.riscv_0.pc !== FINISH; cycle=cycle+1)
            @(negedge clk);
        if (dut.riscv_0.pc !== FINISH || dut.riscv_0.curr_cpu_mode !== 1 || ddr_fault)
            $fatal(1, "VirtIO test stopped at PC=%h mcause=%h", dut.riscv_0.pc, dut.riscv_0.csr_reg.mcause);

        if (dut.riscv_0.regfile[10] !== 32'h74726976 || dut.riscv_0.regfile[11] !== 1 ||
            dut.riscv_0.regfile[12] !== 2 || dut.riscv_0.regfile[13] !== 2048 ||
            dut.riscv_0.regfile[14] !== 0)
            $fatal(1, "Wrong VirtIO register values");
        if (dut.riscv_0.regfile[15] !== 0 || dut.riscv_0.regfile[16] !== 0 ||
            dut.riscv_0.regfile[17] !== 32'hcafe0000 || dut.riscv_0.regfile[18] !== 'h00040000)
            $fatal(1, "CPU did not observe the DMA data or used index");
        for (integer i=0; i<128; i=i+1) begin
            if (ddr['ha00+i] !== (32'hcafe0000+i) || ddr[4096+256+i] !== (32'hface0000+i))
                $fatal(1, "Bad read or write at sector word %d", i);
        end
        if (ddr['h804] !== 'hdead00ef || ddr['h80c] !== 'hdead00ef ||
            ddr['h814] !== 'hdead01ef || ddr['h81c] !== 'hdead02ef || ddr['hb00] !== 0)
            $fatal(1, "Wrong block status or out-of-bounds write");
        if (ddr[USED+1] !== 0 || ddr[USED+2] !== 513 ||
            ddr[USED+3] !== 3 || ddr[USED+4] !== 1 ||
            ddr[USED+5] !== 6 || ddr[USED+6] !== 1 ||
            ddr[USED+7] !== 9 || ddr[USED+8] !== 1)
            $fatal(1, "Wrong used ring entries");
        $display("PASS: Sv32 S-mode VirtIO MMIO, DDR-backed read/write, used ring and error statuses");
        $finish;
    end
endmodule
