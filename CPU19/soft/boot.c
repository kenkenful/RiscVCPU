#include <stdbool.h>
#include <stdint.h>

// The build script supplies the linked load address and the exact raw image size.
#ifndef SD_BOOT_LBA
#define SD_BOOT_LBA 0u
#endif

#define SPI_BASE 0x44a00000u
#define SPI_REG(offset) (*(volatile uint32_t *)(SPI_BASE + (offset)))

#define UART_BASE        0x40600000u
#define UART_TX_ADDR     (UART_BASE + 0x04u)
#define UART_STATUS_ADDR (UART_BASE + 0x08u)
#define UART_TX_FULL     (1u << 3)

enum {
    SPI_SRR = 0x40,
    SPI_CR  = 0x60,
    SPI_SR  = 0x64,
    SPI_DTR = 0x68,
    SPI_DRR = 0x6c,
    SPI_SSR = 0x70,

    SPI_ENABLE = 1u << 1,
    SPI_MASTER = 1u << 2,
    SPI_FIFO_RESET = (1u << 5) | (1u << 6),
    SPI_MANUAL_SS = 1u << 7,
    SPI_RX_EMPTY = 1u << 0,

    SPI_RUN = SPI_MANUAL_SS | SPI_MASTER | SPI_ENABLE,
    SD_BLOCK_BYTES = 512,
    SD_PROGRESS_BYTES = 256 * 1024,
    SD_INIT_RETRIES = 10000,
    SD_TOKEN_RETRIES = 50000,
    SPI_RX_POLL_LIMIT = 100000,
    DDR_BASE = 0x80000000u,
    DDR_END = 0x88000000u
};

#define BOOT_IMAGE_SECTORS ((BOOT_IMAGE_BYTES + SD_BLOCK_BYTES - 1u) / SD_BLOCK_BYTES)

#if defined(BOOT_DISK_BYTES)
#define RAM_DISK_BASE 0x87e00000u
#define RAM_DISK_BYTES 0x00100000u
#define BOOT_IMAGE_LIMIT RAM_DISK_BASE
_Static_assert(BOOT_DISK_BYTES > 0 && BOOT_DISK_BYTES <= RAM_DISK_BYTES &&
                   BOOT_DISK_BYTES % SD_BLOCK_BYTES == 0,
               "RAM disk must contain complete sectors within its reserved range");
extern void boot_supervisor(uintptr_t entry) __attribute__((noreturn));
#elif defined(BOOT_DTB_ADDRESS)
#define BOOT_IMAGE_LIMIT BOOT_DTB_ADDRESS
_Static_assert(BOOT_DTB_ADDRESS >= DDR_BASE && BOOT_DTB_ADDRESS < DDR_END &&
                   BOOT_DTB_ADDRESS % 8u == 0 && BOOT_DTB_BYTES > 0 &&
                   BOOT_DTB_BYTES <= DDR_END - BOOT_DTB_ADDRESS,
               "DTB is outside DDR or is unaligned");
_Static_assert((uint64_t)SD_BOOT_LBA + BOOT_IMAGE_SECTORS +
                   (BOOT_DTB_BYTES - 1u) / SD_BLOCK_BYTES <= UINT32_MAX,
               "DTB exceeds the LBA range");
#else
#define BOOT_IMAGE_LIMIT DDR_END
#endif

#ifdef BOOT_DISK_BYTES
_Static_assert((uint64_t)SD_BOOT_LBA + BOOT_IMAGE_SECTORS +
                   BOOT_DISK_BYTES / SD_BLOCK_BYTES - 1u <= UINT32_MAX,
               "RAM disk exceeds the LBA range");
#endif

_Static_assert(BOOT_IMAGE_BYTES > 0, "Empty boot image");
_Static_assert(BOOT_LOAD_ADDRESS >= DDR_BASE && BOOT_LOAD_ADDRESS % 4u == 0,
               "Boot image is outside DDR or has an unaligned entry");
_Static_assert(BOOT_LOAD_ADDRESS < BOOT_IMAGE_LIMIT &&
                   BOOT_IMAGE_BYTES <= BOOT_IMAGE_LIMIT - BOOT_LOAD_ADDRESS,
               "Boot image exceeds the DDR load region");
_Static_assert((uint64_t)SD_BOOT_LBA <= UINT32_MAX &&
                   (BOOT_IMAGE_BYTES - 1u) / SD_BLOCK_BYTES <= UINT32_MAX - SD_BOOT_LBA,
               "SD image exceeds the LBA range");

static void uart_puts(const char *message)
{
    while (*message) {
        while (*(volatile uint32_t *)UART_STATUS_ADDR & UART_TX_FULL) {
        }
        *(volatile uint32_t *)UART_TX_ADDR = (uint8_t)*message++;
    }
}

static int spi_transfer(uint8_t out)
{
    SPI_REG(SPI_DTR) = out;
    for (unsigned polls = 0; polls < SPI_RX_POLL_LIMIT; ++polls) {
        if ((SPI_REG(SPI_SR) & SPI_RX_EMPTY) == 0) {
            return (uint8_t)SPI_REG(SPI_DRR);
        }
    }
    return -1;
}

// CS remains asserted while the caller reads the rest of the response.
static int sd_command(uint8_t command, uint32_t argument, uint8_t crc)
{
    if (spi_transfer(0x40u | command) < 0 ||
        spi_transfer((uint8_t)(argument >> 24)) < 0 ||
        spi_transfer((uint8_t)(argument >> 16)) < 0 ||
        spi_transfer((uint8_t)(argument >> 8)) < 0 ||
        spi_transfer((uint8_t)argument) < 0 ||
        spi_transfer(crc) < 0) {
        return -1;
    }
    for (unsigned i = 0; i < 8; ++i) {
        int response = spi_transfer(0xff);
        if (response < 0 || (response & 0x80) == 0) {
            return response;
        }
    }
    return -1;
}

static int sd_command_response(uint8_t command, uint32_t argument, uint8_t crc,
                               uint32_t *extra)
{
    SPI_REG(SPI_SSR) = 0xfffffffeu;
    int response = sd_command(command, argument, crc);
    if (extra && (response == 0 || response == 1)) {
        *extra = 0;
        for (unsigned i = 0; i < 4; ++i) {
            int value = spi_transfer(0xff);
            if (value < 0) {
                response = -1;
                break;
            }
            *extra = (*extra << 8) | (uint32_t)value;
        }
    }
    SPI_REG(SPI_SSR) = 0xffffffffu;
    return spi_transfer(0xff) < 0 ? -1 : response;
}

static bool sd_init(void)
{
    SPI_REG(SPI_SRR) = 0x0au;
    SPI_REG(SPI_SSR) = 0xffffffffu;
    SPI_REG(SPI_CR) = SPI_RUN | SPI_FIFO_RESET;

    // With CS and MOSI high, 512 clocks allow at least 1 ms at 400 kHz.
    for (unsigned i = 0; i < 64; ++i) {
        if (spi_transfer(0xff) < 0) {
            return false;
        }
    }
    uint32_t response;
    if (sd_command_response(0, 0, 0x95, 0) != 1 ||
        sd_command_response(8, 0x1aa, 0x87, &response) != 1 ||
        (response & 0xfff) != 0x1aa) {
        return false;
    }
    for (unsigned i = 0; i < SD_INIT_RETRIES; ++i) {
        if (sd_command_response(55, 0, 0x01, 0) != 1) {
            return false;
        }
        int status = sd_command_response(41, 1u << 30, 0x01, 0);
        if (status == 0) {
            // OCR bit 31 is power-up complete, bit 30 selects block addressing.
            return sd_command_response(58, 0, 0x01, &response) == 0 &&
                   (response & 0xc0000000u) == 0xc0000000u;
        }
        if (status != 1) {
            return false;
        }
    }
    return false;
}

static bool sd_read_block(uint32_t lba, volatile uint8_t *target, uint32_t length)
{
    SPI_REG(SPI_SSR) = 0xfffffffeu;
    bool complete = false;
    if (sd_command(17, lba, 0x01) == 0) {
        int token = 0xff;
        for (unsigned i = 0; i < SD_TOKEN_RETRIES && token == 0xff; ++i) {
            token = spi_transfer(0xff);
        }
        if (token == 0xfe) {
            unsigned i;
            for (i = 0; i < SD_BLOCK_BYTES; ++i) {
                int value = spi_transfer(0xff);
                if (value < 0) {
                    break;
                }
                if (i < length) {
                    target[i] = (uint8_t)value;
                }
            }
            // Read the two trailing CRC bytes. SPI CRC checking is disabled.
            complete = i == SD_BLOCK_BYTES &&
                       spi_transfer(0xff) >= 0 && spi_transfer(0xff) >= 0;
        }
    }
    SPI_REG(SPI_SSR) = 0xffffffffu;
    return spi_transfer(0xff) >= 0 && complete;
}

static bool sd_load(uint32_t lba, uintptr_t address, uint32_t bytes)
{
    volatile uint8_t *target = (volatile uint8_t *)address;
#ifdef BOOT_DTB_ADDRESS
    uint32_t copied = 0;
#endif
    while (bytes != 0) {
        uint32_t length = bytes > SD_BLOCK_BYTES ? SD_BLOCK_BYTES : bytes;
        if (!sd_read_block(lba, target, length)) {
            return false;
        }
        ++lba;
        target += length;
        bytes -= length;
#ifdef BOOT_DTB_ADDRESS
        copied += length;
        if (copied % SD_PROGRESS_BYTES == 0) {
            uart_puts("BOOT: copied another 256 KiB\r\n");
        }
#endif
    }
    return true;
}

int main(void)
{
    uart_puts("BOOT: SD to DDR start\r\n");
    if (!sd_init()) {
        uart_puts("BOOT: SD init failed\r\n");
        return 1;
    }
#ifdef BOOT_DTB_ADDRESS
    uart_puts("BOOT: SD init complete\r\n");
#endif

    if (!sd_load(SD_BOOT_LBA, BOOT_LOAD_ADDRESS, BOOT_IMAGE_BYTES)) {
        uart_puts("BOOT: SD read failed\r\n");
        return 1;
    }

#ifdef BOOT_DTB_ADDRESS
    if (!sd_load(SD_BOOT_LBA + BOOT_IMAGE_SECTORS, BOOT_DTB_ADDRESS, BOOT_DTB_BYTES)) {
        uart_puts("BOOT: DTB read failed\r\n");
        return 1;
    }
#endif

#ifdef BOOT_DISK_BYTES
    if (!sd_load(SD_BOOT_LBA + BOOT_IMAGE_SECTORS, RAM_DISK_BASE, BOOT_DISK_BYTES)) {
        uart_puts("BOOT: RAM disk read failed\r\n");
        return 1;
    }
    // The VirtIO capacity includes the unused sectors after the tar archive.
    for (uintptr_t addr = RAM_DISK_BASE + BOOT_DISK_BYTES;
         addr < RAM_DISK_BASE + RAM_DISK_BYTES; addr += sizeof(uint32_t)) {
        *(volatile uint32_t *)addr = 0;
    }
#endif

    uart_puts("BOOT: SD to DDR complete\r\n");
#ifdef BOOT_DISK_BYTES
    boot_supervisor(BOOT_LOAD_ADDRESS);
#elif defined(BOOT_DTB_ADDRESS)
    register uintptr_t hart_id __asm__("a0") = 0;
    register uintptr_t dtb __asm__("a1") = BOOT_DTB_ADDRESS;
    __asm__ volatile ("csrci mstatus, 8\n\tcsrw mie, zero\n\tfence.i\n\tjalr zero, 0(%0)"
                      : : "r" ((uintptr_t)BOOT_LOAD_ADDRESS), "r" (hart_id), "r" (dtb) : "memory");
#else
    __asm__ volatile ("fence.i\n\tjalr zero, 0(%0)"
                      : : "r" ((uintptr_t)BOOT_LOAD_ADDRESS) : "memory");
#endif
    __builtin_unreachable();
}
