#include <stdint.h>

#define UART_RX      (*(volatile const uint32_t *)0x40600000u)
#define UART_TX      (*(volatile uint32_t *)0x40600004u)
#define UART_STATUS  (*(volatile const uint32_t *)0x40600008u)
#define UART_CONTROL (*(volatile uint32_t *)0x4060000cu)

#define UART_RX_VALID (1u << 0)
#define UART_TX_FULL  (1u << 3)
#define UART_IRQ_ENABLE (1u << 4)
#define MIE_MEIE (1u << 11)
#define MCAUSE_EXTERNAL_IRQ 0x8000000bu

#define PLIC_UART_PRIORITY (*(volatile uint32_t *)0x0c000004u)
#define PLIC_ENABLE        (*(volatile uint32_t *)0x0c002000u)
#define PLIC_THRESHOLD     (*(volatile uint32_t *)0x0c200000u)
#define PLIC_CLAIM         (*(volatile uint32_t *)0x0c200004u)
#define PLIC_UART_ID        1u

static void uart_putc(uint8_t byte)
{
    while (UART_STATUS & UART_TX_FULL) {
    }
    UART_TX = byte;
}

__attribute__((interrupt("machine"), aligned(4)))
static void uart_trap(void)
{
    uint32_t cause;
    __asm__ volatile ("csrr %0, mcause" : "=r"(cause));
    if (cause != MCAUSE_EXTERNAL_IRQ) {
        for (;;) {
        }
    }

    uint32_t source = PLIC_CLAIM;
    if (source == PLIC_UART_ID) {
        // TX FIFOが空になったときも割り込む。受信データがある間だけエコーする。
        while (UART_STATUS & UART_RX_VALID) {
            uart_putc((uint8_t)UART_RX);
        }
        PLIC_CLAIM = source;
    }
}

int main(void)
{
    __asm__ volatile ("csrw mtvec, %0" :: "r"(uart_trap) : "memory");
    PLIC_UART_PRIORITY = 1;
    PLIC_THRESHOLD = 0;
    PLIC_ENABLE = 1u << PLIC_UART_ID;
    UART_CONTROL = UART_IRQ_ENABLE;
    for (const char *p = "UART IRQ READY\r\n"; *p; ++p) {
        uart_putc((uint8_t)*p);
    }

    __asm__ volatile ("csrs mie, %0\n\tcsrsi mstatus, 8" :: "r"(MIE_MEIE) : "memory");
    for (;;) {
        __asm__ volatile ("nop");
    }
}
