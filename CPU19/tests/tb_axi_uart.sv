`timescale 1ns/1ps

module tb_sd_ddr;
    reg clk = 0, reset = 1, ddr_ready = 0;
    always #5 clk = ~clk;
    wire ddr_fault, uart_en;
    wire [7:0] uart_tx_data;
    wire [31:0] m_axi_awaddr, m_axi_wdata, m_axi_araddr;
    wire [2:0] m_axi_awprot, m_axi_arprot;
    wire [3:0] m_axi_wstrb;
    wire m_axi_awvalid, m_axi_wvalid, m_axi_bready, m_axi_arvalid, m_axi_rready;
    reg m_axi_bvalid = 0, m_axi_rvalid = 0;
    reg [1:0] m_axi_bresp = 0;
    reg [1:0] m_axi_rresp = 0;
    reg [31:0] m_axi_rdata;
    reg have_aw = 0, have_w = 0, have_ar = 0;
    reg [31:0] awaddr, wdata, araddr;
    reg [3:0] wstrb;
    integer cycle = 0;
    wire m_axi_awready = !have_aw && !m_axi_bvalid && cycle % 5 == 0;
    wire m_axi_wready = !have_w && !m_axi_bvalid && cycle % 7 == 0;
    wire m_axi_arready = !have_ar && !m_axi_rvalid && cycle % 4 == 0;
    reg uart_irq = 0;
    top dut (.*);

    localparam [31:0] SD_LBA = 23;
    reg [7:0] image [0:262143];
    bit os_boot;
    localparam integer OS_DDR_WORD = 16385;
    localparam integer DISK_DDR_WORD = OS_DDR_WORD + 262144;
    string os_commands = "hello\015readfile\015writefile\015readfile\015";
    string os_uart = "";
    integer os_prompt_count = 0;
    reg [7:0] previous_uart = 0;
    // Test windows cover low DDR, the last word, and the OS and disk regions.
    reg [31:0] ddr [0:DISK_DDR_WORD+262143];

    function automatic integer ddr_word(input [31:0] addr);
        if (addr[31:16] == 16'h8000) return int'(addr[15:2]);
        if (addr == 32'h87fffffc) return 16384;
        if (os_boot && addr[31:20] == 12'h802) return OS_DDR_WORD + int'(addr[19:2]);
        if (os_boot && addr[31:20] == 12'h87e) return DISK_DDR_WORD + int'(addr[19:2]);
        $fatal(1, "Unexpected DDR model address %h", addr);
        return 0;
    endfunction
    integer image_size, blocks = 0, fetches = 0, uart_count = 0;
    string expected_uart, boot_uart;
    bit timer_tasks;
    bit uart_irq_enabled;
    integer uart_rx_available = 0, uart_rx_index = 0, uart_traps = 0;
    localparam [31:0] UART_TEST_INPUT = "Ab!?";

    task automatic pulse_uart_irq;
        @(negedge clk);
        uart_irq = uart_irq_enabled;
        @(negedge clk);
        uart_irq = 0;
    endtask
    integer timer_irqs = 0;
    integer timer_period = 0;
    reg [63:0] last_irq_time;
    localparam TASK_LINE_BYTES = 8;
    localparam TASK_COUNT = 3;
    reg [31:0] task_sp [0:TASK_COUNT-1];
    integer cpu_fetches = 0, data_reads = 0;
    integer error_mode = 0;
    wire ddr_fetch = dut.riscv_0.fetch_ddr;

    reg [7:0] packet [0:5], sd_rx;
    reg sd_selected = 0, sd_pending = 0, sd_ready = 0;
    integer sent = 0, incoming = 0, cmd = 0, clocks = 0;

    task automatic sd_transfer(input [7:0] out);
        if (sd_pending) $fatal(1, "SD RX FIFO not drained");
        sd_pending = 1;
        sd_rx = 8'hff;
        if (!sd_selected) begin
            if (out != 8'hff) $fatal(1, "Dummy clocks must keep MOSI high");
            clocks = clocks + 8;
        end else if (sent < 6) begin
            packet[sent] = out;
            sent = sent + 1;
            if (sent == 6) begin
                cmd = packet[0] & 8'h3f;
                case (cmd)
                    0: if (clocks < 74 || packet[5] != 8'h95) $fatal(1, "Invalid CMD0");
                    8: if ({packet[3],packet[4],packet[5]} != 24'h01aa87) $fatal(1, "Invalid CMD8");
                    41: if (packet[1] != 8'h40) $fatal(1, "Missing HCS");
                    17: begin
                        if ({packet[1],packet[2],packet[3],packet[4]} != SD_LBA + blocks)
                            $fatal(1, "Wrong SD sector");
                        blocks = blocks + 1;
                    end
                endcase
            end
        end else begin
            case (cmd)
                0, 55: if (incoming == 0) sd_rx = 1;
                8: case (incoming)
                    0, 3: sd_rx = 1;
                    1, 2: sd_rx = 0;
                    4: sd_rx = 8'haa;
                endcase
                41: if (incoming == 0) begin
                    sd_rx = sd_ready ? 0 : 1;
                    sd_ready = 1;
                end
                58: if (incoming < 5) sd_rx = incoming == 1 ? 8'hc0 : 0;
                17: begin
                    if (incoming == 0) sd_rx = 0;
                    else if (incoming == 2) sd_rx = 8'hfe;
                    else if (incoming >= 3 && incoming < 515 &&
                             (blocks - 1)*512 + incoming - 3 < image_size)
                        sd_rx = image[(blocks - 1)*512 + incoming - 3];
                end
                default: $fatal(1, "Unexpected SD command %0d", cmd);
            endcase
            incoming = incoming + 1;
        end
    endtask

    function automatic bit uart_contains(input string fragment);
        for (integer i = 0; i <= os_uart.len()-fragment.len(); i = i+1)
            if (os_uart.substr(i, i+fragment.len()-1) == fragment) return 1;
        return 0;
    endfunction

    initial begin
        integer fd;
        os_boot = $test$plusargs("OS_BOOT");
        timer_tasks = $test$plusargs("TIMER_TASKS");
        if (timer_tasks) begin
            if (!$value$plusargs("TIMER_PERIOD=%d", timer_period) || timer_period < 128)
                $fatal(1, "Specify a test timer period of at least 128 cycles");
            boot_uart = "BOOT: SD to DDR start\015\012BOOT: SD to DDR complete\015\012TIMER TASKS\015\012";
            expected_uart = {boot_uart, "TASK A\015\012TASK B\015\012TASK C\015\012TASK A\015\012TASK B\015\012TASK C\015\012TASK A\015\012TASK B\015\012TASK C\015\012"};
        end else begin
            boot_uart = "BOOT: SD to DDR start\015\012BOOT: SD to DDR complete\015\012UART IRQ READY\015\012";
            expected_uart = {boot_uart, UART_TEST_INPUT};
        end
        if ($value$plusargs("DDR_ERROR=%d", error_mode)) begin end
        fd = $fopen(os_boot ? "os.sd.bin" : "test.sd.bin", "rb");
        image_size = $fread(image, fd);
        $fclose(fd);
        if (image_size <= 0 || (timer_tasks && image_size < 513)) $fatal(1, "Unexpected SD image size");
        for (integer i = 0; i <= 16384; i = i + 1) ddr[i] = 0;
        if (os_boot) ddr[DISK_DDR_WORD+262143] = 32'hdeadbeef;
        repeat (3) @(negedge clk);
        reset = 0;
        if (error_mode == 3) begin
            // Exercise the serialized read/write pair against the AXI DDR model.
            dut.mem0.mem[0] = 32'h800040b7; // lui x1,0x80004
            dut.mem0.mem[1] = 32'h00500113; // addi x2,x0,5
            dut.mem0.mem[2] = {5'd0, 2'b00, 5'd2, 5'd1, 3'b010, 5'd3, 7'h2f}; // amoadd.w
            dut.mem0.mem[3] = {5'd2, 2'b00, 5'd0, 5'd1, 3'b010, 5'd4, 7'h2f}; // lr.w
            dut.mem0.mem[4] = {5'd3, 2'b00, 5'd2, 5'd1, 3'b010, 5'd5, 7'h2f}; // sc.w
            dut.mem0.mem[5] = 32'h0000a303; // lw x6,0(x1)
            dut.mem0.mem[6] = 32'h0000a383; // lw x7,0(x1): hit
            dut.mem0.mem[7] = 32'h002080a3; // sb x2,1(x1): invalidate the cached word
            dut.mem0.mem[8] = 32'h0000a403; // lw x8,0(x1): refill with the new byte
            dut.mem0.mem[9] = 32'h0000100f; // fence.i: invalidate the cache
            dut.mem0.mem[10] = 32'h0000a483; // lw x9,0(x1): refill after fence.i
            // The last word of DDR and the first 64 KiB share a cache index.
            dut.mem0.mem[11] = 32'h88000537; // lui x10,0x88000
            dut.mem0.mem[12] = 32'hfe252e23; // sw x2,-4(x10)
            dut.mem0.mem[13] = 32'h800105b7; // lui x11,0x80010
            dut.mem0.mem[14] = 32'hffc5a603; // lw x12,-4(x11)
            dut.mem0.mem[15] = 32'hffc52683; // lw x13,-4(x10)
            dut.mem0.mem[16] = 32'h0000006f; // loop
            ddr[4096] = 10;
            ddr[16383] = 32'h12345678;
        end
        repeat (12) @(negedge clk);
        ddr_ready = 1;

        if (os_boot) begin
            wait (os_prompt_count >= 1);
            @(negedge clk);
            uart_rx_available = os_commands.len();
            wait (os_prompt_count >= 5);
            if (!uart_contains("Hello world from shell!") ||
                !uart_contains("Can you see me?") || !uart_contains("Hello from shell!") ||
                uart_rx_index != os_commands.len() || blocks != (image_size+511)/512 ||
                ddr[DISK_DDR_WORD+128] !== 32'h6c6c6548 ||
                ddr[DISK_DDR_WORD+262143] !== 0)
                $fatal(1, "OS shell or RAM disk verification failed");
            $display("PASS: SD boot, UART SBI, upstream shell and VirtIO readfile/writefile");
            $finish;
        end else if (error_mode == 3) begin
            wait (dut.riscv_0.pc == 64);
            if (dut.riscv_0.regfile[3] !== 10 || dut.riscv_0.regfile[4] !== 15 ||
                dut.riscv_0.regfile[5] !== 0 || dut.riscv_0.regfile[6] !== 5 ||
                dut.riscv_0.regfile[7] !== 5 || dut.riscv_0.regfile[8] !== 32'h505 ||
                dut.riscv_0.regfile[9] !== 32'h505 || ddr[4096] !== 32'h505 || data_reads != 7 ||
                dut.riscv_0.regfile[12] !== 32'h12345678 ||
                dut.riscv_0.regfile[13] !== 5 || ddr[16384] !== 5)
                $fatal(1, "Incorrect cached atomics, loads, or AXI read count");
            $display("PASS: DDR AMO, LR/SC, read hit, byte store and FENCE.I");
            $finish;
        end else if (error_mode == 0) begin
            // DDRの初回フェッチを待ち、起動コードが.bssとタスクスタックを使う前に転送を検査する。
            wait (fetches != 0);
            for (integer i = 0; i < image_size; i = i + 1)
                if (ddr[i/4][8*(i%4)+:8] !== image[i])
                    $fatal(1, "Wrong copied byte at %0d", i);
            for (integer i = image_size; i < ((image_size+511)/512)*512; i = i + 1)
                if (ddr[i/4][8*(i%4)+:8] !== 0) $fatal(1, "SD sector padding was copied");
            if (!timer_tasks) begin
                wait (uart_count == boot_uart.len() && dut.riscv_0.csr_reg.mstatus.mie);
                // A TX-empty interrupt alone must produce no echo.
                pulse_uart_irq();
                wait (uart_traps == 1 && dut.riscv_0.csr_reg.mstatus.mie);
                repeat (8) @(negedge clk);
                uart_rx_available = 2;
                pulse_uart_irq();
                wait (uart_count == boot_uart.len() + 2 && dut.riscv_0.csr_reg.mstatus.mie);
                @(negedge clk);
                uart_rx_available = 4;
                pulse_uart_irq();
                wait (uart_count == expected_uart.len() && dut.riscv_0.csr_reg.mstatus.mie);
                if (uart_rx_index != 4 || uart_traps != 3)
                    $fatal(1, "Expected all RX bytes and three external interrupts");
                $display("PASS: UART TX-empty interrupt and two RX bursts echoed from the handler");
            end else begin
                wait (uart_count == expected_uart.len());
                if (blocks != (image_size+511)/512)
                    $fatal(1, "Wrong number of SD sectors");
                if (timer_irqs != 8)
                    $fatal(1, "Expected eight timer interrupts, got %0d", timer_irqs);
                if (cpu_fetches <= fetches)
                    $fatal(1, "Expected DDR instruction fetches to hit in cache");
                $display("PASS: SD boot and three rounds of task switching (timer IRQs: %0d, DDR fetches: %0d AXI, %0d CPU)",
                         timer_irqs, fetches, cpu_fetches);
            end
            $finish;
        end else begin
            wait (ddr_fault);
            repeat (10) @(negedge clk);
            if (m_axi_arvalid || m_axi_awvalid || dut.riscv_0.active)
                $fatal(1, "CPU did not stop on DDR AXI error");
            case (error_mode)
                4: $display("PASS: DDR fetch error halts CPU");
                1: $display("PASS: DDR write error halts CPU");
                2: $display("PASS: DDR data read error halts CPU");
            endcase
            $finish;
        end
    end
    initial begin
        @(negedge clk);
        repeat (os_boot ? 100000000 : 1000000) @(negedge clk);
        $fatal(1, "Timeout PC=%h UART bytes=%0d", dut.riscv_0.pc, uart_count);
    end

    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (dut.riscv_0.interrupt_take && (dut.riscv_0.interrupt_code == 11))
            uart_traps <= uart_traps + 1;
        if (dut.riscv_0.interrupt_take && (dut.riscv_0.interrupt_code != 11)) begin
            if (timer_tasks && timer_irqs != 0 &&
                (dut.clint_0.mtime - last_irq_time < timer_period - 128 ||
                 dut.clint_0.mtime - last_irq_time > timer_period + 128))
                $fatal(1, "Timer interrupt outside the expected period");
            last_irq_time <= dut.clint_0.mtime;
            timer_irqs <= timer_irqs + 1;
        end
        if (ddr_fetch && dut.mmio_ready) cpu_fetches <= cpu_fetches + 1;
        if (!ddr_ready && (m_axi_arvalid || m_axi_awvalid || m_axi_wvalid))
            $fatal(1, "AXI request before DDR calibration");
        if (!reset && ddr_ready) begin
            if (m_axi_awvalid && m_axi_awready) begin
                have_aw <= 1;
                awaddr <= m_axi_awaddr;
            end
            if (m_axi_wvalid && m_axi_wready) begin
                have_w <= 1;
                wdata <= m_axi_wdata;
                wstrb <= m_axi_wstrb;
            end
            if (m_axi_bvalid && m_axi_bready) m_axi_bvalid <= 0;
            if (have_aw && have_w) begin
                have_aw <= 0;
                have_w <= 0;
                m_axi_bvalid <= 1;
                m_axi_bresp <= 0;
                if (awaddr >= 32'h80000000 && awaddr < 32'h88000000 && error_mode == 1) begin
                    m_axi_bresp <= 2'b10;
                end else if (awaddr >= 32'h80000000 && awaddr < 32'h88000000) begin
                    for (integer lane = 0; lane < 4; lane = lane + 1)
                        if (wstrb[lane]) ddr[ddr_word(awaddr)][8*lane+:8] <= wdata[8*lane+:8];
                end else case (awaddr)
                    32'h44a00040, 32'h44a00060: ;
                    32'h44a00070: begin
                        sd_selected = !wdata[0];
                        sent = 0;
                        incoming = 0;
                    end
                    32'h44a00068: sd_transfer(wdata[7:0]);
                    32'h4060000c: uart_irq_enabled <= wdata[4];
                    32'h40600004: begin
                        if (os_boot) begin
                            $write("%c", wdata[7:0]);
                            if (wdata[7:0] == 10) $fflush();
                            os_uart = $sformatf("%s%c", os_uart, wdata[7:0]);
                            if (previous_uart == ">" && wdata[7:0] == " ")
                                os_prompt_count <= os_prompt_count + 1;
                            previous_uart <= wdata[7:0];
                        end else begin
                            if (!timer_tasks && uart_count >= boot_uart.len() &&
                                (dut.riscv_0.csr_reg.mstatus.mie ||
                                 dut.riscv_0.csr_reg.mcause !== 32'h8000000b))
                                $fatal(1, "UART echo outside external interrupt handler");
                            // 行の先頭でSPを確認し、別スタックへの切り替えと同じSPへの復帰を検証する。
                            if (timer_tasks && error_mode == 0 && uart_count >= boot_uart.len() &&
                                (uart_count - boot_uart.len()) % TASK_LINE_BYTES == 0) begin
                                integer line, task_index;
                                line = (uart_count - boot_uart.len()) / TASK_LINE_BYTES;
                                task_index = line % TASK_COUNT;
                                if (timer_tasks && timer_irqs != line)
                                    $fatal(1, "Task changed outside the timer schedule");
                                if (line < TASK_COUNT) begin
                                    if (dut.riscv_0.regfile[2][3:0] !== 0 ||
                                        dut.riscv_0.regfile[2] < 32'h80000000 ||
                                        dut.riscv_0.regfile[2] >= 32'h80004000)
                                        $fatal(1, "Invalid DDR task stack pointer");
                                    for (integer earlier = 0; earlier < task_index; earlier = earlier + 1)
                                        if (task_sp[earlier] == dut.riscv_0.regfile[2])
                                            $fatal(1, "Task stack was reused");
                                    task_sp[task_index] <= dut.riscv_0.regfile[2];
                                end else if (task_sp[task_index] !== dut.riscv_0.regfile[2])
                                    $fatal(1, "Task did not resume on its own stack");
                            end
                            if (wdata[7:0] !== expected_uart[uart_count])
                                $fatal(1, "Unexpected UART byte %h at %0d", wdata[7:0], uart_count);
                            if (uart_count == 0 && dut.riscv_0.pc >= 32'h4000)
                                $fatal(1, "Boot message should execute in BRAM");
                        end
                        uart_count <= uart_count + 1;
                    end
                    default: $fatal(1, "Unexpected AXI write %h", awaddr);
                endcase
            end

            if (m_axi_arvalid && m_axi_arready) begin
                have_ar <= 1;
                araddr <= m_axi_araddr;
            end
            if (m_axi_rvalid && m_axi_rready) m_axi_rvalid <= 0;
            if (have_ar && cycle % 3 == 0) begin
                have_ar <= 0;
                m_axi_rvalid <= 1;
                m_axi_rresp <= 0;
                if (araddr >= 32'h80000000 && araddr < 32'h88000000) begin
                    m_axi_rdata <= ddr[ddr_word(araddr)];
                    if ((error_mode == 4 && ddr_fetch) || (error_mode == 2 && !ddr_fetch))
                        m_axi_rresp <= 2'b10;
                    if (ddr_fetch) begin
                        if (fetches == 0 && araddr != (os_boot ? 32'h80200000 : 32'h80000000))
                            $fatal(1, "Wrong DDR entry point");
                        fetches <= fetches + 1;
                    end else data_reads <= data_reads + 1;
                end else case (araddr)
                    32'h40600000: begin
                        if (uart_rx_index >= uart_rx_available)
                            $fatal(1, "UART RX FIFO underflow");
                        if (os_boot) m_axi_rdata <= os_commands[uart_rx_index];
                        else m_axi_rdata <= {24'b0, UART_TEST_INPUT[31-8*uart_rx_index-:8]};
                        uart_rx_index <= uart_rx_index + 1;
                    end
                    32'h40600008: m_axi_rdata <= {31'b0, uart_rx_index < uart_rx_available};
                    32'h44a00064: m_axi_rdata <= sd_pending ? 0 : 1;
                    32'h44a0006c: begin
                        if (!sd_pending) $fatal(1, "SD RX FIFO underflow");
                        m_axi_rdata <= {24'b0, sd_rx};
                        sd_pending = 0;
                    end
                    default: $fatal(1, "Unexpected AXI read %h", araddr);
                endcase
            end
        end
    end
endmodule
