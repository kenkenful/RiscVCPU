`default_nettype none
`include "define.sv"

// CPU19向けlegacy virtio-blk。キュー0、16エントリ、512バイト単位の同期転送。
module virtio (
    input wire clk, reset,
    input wire req_valid, req_write,
    input wire [11:0] req_offset,
    input wire [31:0] req_wdata,
    output wire req_ready,
    output reg req_error,
    output reg [31:0] req_rdata,

    output reg dma_valid, dma_write,
    output reg [31:0] dma_addr, dma_wdata,
    output reg [3:0] dma_wstrb,
    input wire dma_ready, dma_error,
    input wire [31:0] dma_rdata
);
    localparam [11:0] MAGIC = 'h000, VERSION = 'h004, DEVICE_ID = 'h008,
                      PAGE_SIZE = 'h028, QUEUE_SEL = 'h030, QUEUE_NUM_MAX = 'h034,
                      QUEUE_NUM = 'h038, QUEUE_ALIGN = 'h03c, QUEUE_PFN = 'h040,
                      QUEUE_NOTIFY = 'h050, STATUS = 'h070, CAPACITY_LO = 'h100;
    localparam [31:0] SECTOR_COUNT = VIRTIO_DISK_BYTES / 512;
    localparam [7:0] BLK_OK = 0, BLK_IOERR = 1, BLK_UNSUPP = 2;

    typedef enum logic [3:0] {
        IDLE, AVAIL_INDEX, AVAIL_HEAD, DESC_READ, DESC_CHECK, HEADER_READ,
        DATA_READ, DATA_WRITE, STATUS_WRITE, USED_ID, USED_LEN, USED_INDEX, REPLY
    } state_t;
    state_t state;

    reg [31:0] page_size, queue_sel, queue_num, queue_align, queue_pfn;
    reg [7:0] device_status;
    reg [15:0] last_avail, used_index, avail_index;
    reg [3:0] head, desc_index;
    reg [1:0] desc_stage, word_index;
    reg [31:0] desc_addr, desc_addr_hi, desc_len, desc_flags_next;
    reg [31:0] header_addr, buffer_addr, status_addr;
    reg [15:0] buffer_flags;
    reg [31:0] block_type, sector, disk_addr, transfer_word;
    reg [6:0] transfer_index;
    reg [7:0] block_status;
    reg [31:0] used_length;

    wire [31:0] queue_base = {queue_pfn[19:0], 12'b0};
    wire [31:0] avail_base = queue_base + 32'd256;
    wire [31:0] used_base = queue_base + 32'd4096;
    wire [31:0] disk_word_addr = disk_addr + {23'b0, transfer_index, 2'b00};
    wire [31:0] data_word_addr = buffer_addr + {23'b0, transfer_index, 2'b00};
    wire [15:0] avail_pending = dma_rdata[31:16] - last_avail;
    wire [15:0] next_used = used_index + 16'd1;
    wire [15:0] next_avail = last_avail + 16'd1;
    wire [15:0] avail_head = last_avail[0] ? dma_rdata[31:16] : dma_rdata[15:0];

    // ディスク領域は記述子やゲストバッファに使えない。
    function automatic guest_range(input [31:0] addr, input [31:0] bytes);
        guest_range = addr >= DDR_BASE && addr < VIRTIO_DISK_BASE &&
                      bytes <= VIRTIO_DISK_BASE - addr;
    endfunction

    wire queue_configured = page_size == 4096 && queue_align == 4096 &&
                            queue_num == 16 && queue_pfn[31:20] == 0 &&
                            guest_range(queue_base, 32'd8192);
    wire desc_valid = desc_addr_hi == 0 &&
        (desc_stage == 0 ? (desc_len == 16 && desc_flags_next[15:0] == 1 &&
                           desc_flags_next[31:16] < 16 && desc_addr[1:0] == 0 &&
                           guest_range(desc_addr, 16)) :
         desc_stage == 1 ? (desc_len == 512 && (desc_flags_next[15:0] == 1 ||
                            desc_flags_next[15:0] == 3) && desc_flags_next[31:16] < 16 &&
                            desc_addr[1:0] == 0 && guest_range(desc_addr, 512)) :
                          (desc_len >= 1 && desc_flags_next[15:0] == 2 &&
                           guest_range(desc_addr, 1)));

    assign req_ready = !reset && state == REPLY;

    always_comb begin
        dma_valid = !reset;
        dma_write = 0;
        dma_addr = 0;
        dma_wdata = 0;
        dma_wstrb = 0;
        case (state)
            AVAIL_INDEX: dma_addr = avail_base;
            AVAIL_HEAD:  dma_addr = avail_base + 4 + {27'b0, last_avail[3:1], 2'b00};
            DESC_READ:   dma_addr = queue_base + {24'b0, desc_index, word_index, 2'b00};
            HEADER_READ: dma_addr = header_addr + {28'b0, word_index, 2'b00};
            DATA_READ:   dma_addr = block_type == 0 ? disk_word_addr : data_word_addr;
            DATA_WRITE: begin
                dma_addr = block_type == 0 ? data_word_addr : disk_word_addr;
                dma_wdata = transfer_word;
                dma_wstrb = 4'b1111;
                dma_write = 1;
            end
            STATUS_WRITE: begin
                dma_addr = {status_addr[31:2], 2'b00};
                dma_wdata = {4{block_status}};
                dma_wstrb = 4'b0001 << status_addr[1:0];
                dma_write = 1;
            end
            USED_ID, USED_LEN: begin
                dma_addr = used_base + 4 + {25'b0, used_index[3:0], 3'b000} +
                           (state == USED_LEN ? 32'd4 : 32'd0);
                dma_wdata = state == USED_ID ? {28'b0, head} : used_length;
                dma_wstrb = 4'b1111;
                dma_write = 1;
            end
            USED_INDEX: begin
                dma_addr = used_base;
                dma_wdata = {next_used, 16'b0};
                dma_wstrb = 4'b1100;
                dma_write = 1;
            end
            default: dma_valid = 0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            device_status <= 0;
            queue_sel <= 0;
            queue_num <= 0;
            queue_align <= 4096;
            queue_pfn <= 0;
            page_size <= 0;
            last_avail <= 0;
            used_index <= 0;
            req_error <= 0;
            req_rdata <= 0;
        end else if (dma_valid && dma_ready && dma_error) begin
            req_error <= 1;
            state <= REPLY;
        end else begin
            case (state)
                IDLE: if (req_valid) begin
                    req_error <= 0;
                    req_rdata <= 0;
                    state <= REPLY;
                    if (req_write) begin
                        case (req_offset)
                            PAGE_SIZE: page_size <= req_wdata;
                            QUEUE_SEL: queue_sel <= req_wdata;
                            QUEUE_NUM: if (queue_sel == 0) queue_num <= req_wdata;
                            QUEUE_ALIGN: if (queue_sel == 0) queue_align <= req_wdata;
                            QUEUE_PFN: if (queue_sel == 0) begin
                                queue_pfn <= req_wdata;
                                last_avail <= 0;
                                used_index <= 0;
                            end
                            STATUS: begin
                                device_status <= req_wdata[7:0];
                                if (req_wdata[7:0] == 0) begin
                                    page_size <= 0;
                                    queue_sel <= 0;
                                    queue_num <= 0;
                                    queue_align <= 4096;
                                    queue_pfn <= 0;
                                    last_avail <= 0;
                                    used_index <= 0;
                                end
                            end
                            QUEUE_NOTIFY: if (req_wdata == 0 && device_status[2]) begin
                                if (queue_configured) state <= AVAIL_INDEX;
                                else req_error <= 1;
                            end
                            default: begin end
                        endcase
                    end else begin
                        case (req_offset)
                            MAGIC: req_rdata <= 32'h7472_6976;
                            VERSION: req_rdata <= 1;
                            DEVICE_ID: req_rdata <= 2;
                            PAGE_SIZE: req_rdata <= page_size;
                            QUEUE_SEL: req_rdata <= queue_sel;
                            QUEUE_NUM_MAX: req_rdata <= queue_sel == 0 ? 32'd16 : 32'd0;
                            QUEUE_NUM: req_rdata <= queue_sel == 0 ? queue_num : 32'd0;
                            QUEUE_ALIGN: req_rdata <= queue_sel == 0 ? queue_align : 32'd0;
                            QUEUE_PFN: req_rdata <= queue_sel == 0 ? queue_pfn : 32'd0;
                            STATUS: req_rdata <= {24'b0, device_status};
                            CAPACITY_LO: req_rdata <= SECTOR_COUNT; // 上位32ビットは0
                            default: begin end
                        endcase
                    end
                end
                AVAIL_INDEX: if (dma_ready) begin
                    avail_index <= dma_rdata[31:16];
                    if (avail_pending == 0) state <= REPLY;
                    else if (avail_pending <= 16) state <= AVAIL_HEAD;
                    else begin
                        req_error <= 1;
                        state <= REPLY;
                    end
                end
                AVAIL_HEAD: if (dma_ready) begin
                    if (avail_head < 16) begin
                        head <= avail_head[3:0];
                        desc_index <= avail_head[3:0];
                        desc_stage <= 0;
                        word_index <= 0;
                        state <= DESC_READ;
                    end else begin
                        req_error <= 1;
                        state <= REPLY;
                    end
                end
                DESC_READ: if (dma_ready) begin
                    case (word_index)
                        0: desc_addr <= dma_rdata;
                        1: desc_addr_hi <= dma_rdata;
                        2: desc_len <= dma_rdata;
                        3: begin
                            desc_flags_next <= dma_rdata;
                            state <= DESC_CHECK;
                        end
                    endcase
                    word_index <= word_index + 2'd1;
                end
                DESC_CHECK: begin
                    if (!desc_valid) begin
                        req_error <= 1;
                        state <= REPLY;
                    end else if (desc_stage == 2) begin
                        status_addr <= desc_addr;
                        state <= HEADER_READ;
                    end else begin
                        if (desc_stage == 0) header_addr <= desc_addr;
                        else begin
                            buffer_addr <= desc_addr;
                            buffer_flags <= desc_flags_next[15:0];
                        end
                        desc_index <= desc_flags_next[19:16];
                        desc_stage <= desc_stage + 2'd1;
                        state <= DESC_READ;
                    end
                end
                HEADER_READ: if (dma_ready) begin
                    word_index <= word_index + 2'd1;
                    case (word_index)
                        0: block_type <= dma_rdata;
                        2: sector <= dma_rdata;
                        3: begin
                            transfer_index <= 0;
                            disk_addr <= VIRTIO_DISK_BASE + (sector << 9);
                            used_length <= 1;
                            if (block_type > 1) begin
                                block_status <= BLK_UNSUPP;
                                state <= STATUS_WRITE;
                            end else if (dma_rdata != 0 || sector >= SECTOR_COUNT ||
                                         buffer_flags[1] != (block_type == 0)) begin
                                block_status <= BLK_IOERR;
                                state <= STATUS_WRITE;
                            end else begin
                                block_status <= BLK_OK;
                                used_length <= block_type == 0 ? 32'd513 : 32'd1;
                                state <= DATA_READ;
                            end
                        end
                        default: begin end
                    endcase
                end
                DATA_READ: if (dma_ready) begin
                    transfer_word <= dma_rdata;
                    state <= DATA_WRITE;
                end
                DATA_WRITE: if (dma_ready) begin
                    transfer_index <= transfer_index + 7'd1;
                    if (transfer_index == 127) state <= STATUS_WRITE;
                    else state <= DATA_READ;
                end
                STATUS_WRITE: if (dma_ready) state <= USED_ID;
                USED_ID:      if (dma_ready) state <= USED_LEN;
                USED_LEN:     if (dma_ready) state <= USED_INDEX;
                USED_INDEX:   if (dma_ready) begin
                    last_avail <= next_avail;
                    used_index <= next_used;
                    if (next_avail == avail_index) state <= REPLY;
                    else state <= AVAIL_HEAD;
                end
                REPLY: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
