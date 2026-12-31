#include <stdint.h>

#define UART_BASE        0x40600000u
#define UART_TX_ADDR     (UART_BASE + 0x04u)
#define UART_STATUS_ADDR (UART_BASE + 0x08u)
#define UART_TX_FULL     (1u << 3)

// AXI UART Liteの送信FIFOに空きができるまで待ち、1文字を書き込みます。
static void uart_putc(char c)
{
    while (*(volatile unsigned int *)UART_STATUS_ADDR & UART_TX_FULL) {
    }
    *(volatile unsigned int *)UART_TX_ADDR = (unsigned char)c;
}

static void uart_puts(const char *message)
{
    while (*message) {
        uart_putc(*message++);
    }
}

static int ddr_test(void)
{
    volatile unsigned int *low = (volatile unsigned int *)0x8000fffcu;
    volatile unsigned int *high = (volatile unsigned int *)0x87fffffcu;

    // アドレスの異なる2ワードと、バイト単位の書き込みを確認します。
    *low = 0x12345678u;
    *high = 0xa5a55a5au;
    if (*low != 0x12345678u || *high != 0xa5a55a5au) {
        return 0;
    }
    ((volatile unsigned char *)low)[1] = 0xcc;
    return *low == 0x1234cc78u && *high == 0xa5a55a5au;
}

enum { TASK_COUNT = 3, STACK_WORDS = 128 };

struct context_frame {
    uint32_t saved_registers[12];
    uintptr_t return_address;
    uint32_t padding[3];
};

_Static_assert(sizeof(struct context_frame) == 64, "context.S frame size");

struct task_stack {
    uint32_t space[STACK_WORDS - sizeof(struct context_frame) / sizeof(uint32_t)];
    struct context_frame start_frame;
};

static struct task_stack stacks[TASK_COUNT] __attribute__((aligned(16)));
static struct context_frame *saved_sp[TASK_COUNT], *main_sp;

extern void switch_context(struct context_frame **next, struct context_frame **current);

// 初回は保存フレームの復帰アドレスから起動し、次回は切り替えの直後から再開する。
void task1(void)
{
    for (;;) {
        uart_puts("TASK A\r\n");
        switch_context(&saved_sp[1], &saved_sp[0]);
    }
}

void task2(void)
{
    for (;;) {
        uart_puts("TASK B\r\n");
        switch_context(&saved_sp[2], &saved_sp[1]);
    }
}

void task3(void)
{
    for (;;) {
        uart_puts("TASK C\r\n");
        switch_context(&saved_sp[0], &saved_sp[2]);
    }
}

int main(void)
{
    if (!ddr_test()) {
        uart_puts("DDR FAIL\r\n");
        return 1;
    }
    uart_puts("DDR OK\r\n");

    void (*const task_entry[TASK_COUNT])(void) = { task1, task2, task3 };
    for (unsigned i = 0; i < TASK_COUNT; ++i) {
        stacks[i].start_frame.return_address = (uintptr_t)task_entry[i];
        saved_sp[i] = &stacks[i].start_frame;
    }
    switch_context(&saved_sp[0], &main_sp);
    return 0;
}
