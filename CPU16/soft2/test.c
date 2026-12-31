#include <stdint.h>

#define UART_TX     (*(volatile uint32_t *)0x20000004u)
#define UART_STATUS (*(volatile const uint32_t *)0x20000008u)
#define UART_TX_FULL (1u << 3)
#define MTIME_LOW    (*(volatile const uint32_t *)0x20000020u)
#define MTIME_HIGH   (*(volatile const uint32_t *)0x20000024u)
#define MTIMECMP_LOW (*(volatile uint32_t *)0x20000040u)
#define MTIMECMP_HIGH (*(volatile uint32_t *)0x20000044u)

#ifndef TIMER_PERIOD_CYCLES
#define TIMER_PERIOD_CYCLES 2000000u   // 20 MHzで100 ms
#endif
_Static_assert(TIMER_PERIOD_CYCLES > 0, "timer period must be positive");

enum { TASK_COUNT = 3, STACK_BYTES = 1024 };

struct context_frame {
    uint32_t mepc;
    uint32_t registers[31];
};

_Static_assert(sizeof(struct context_frame) == 128, "context.S frame size");

struct task_stack {
    uint8_t space[STACK_BYTES - sizeof(struct context_frame)];
    struct context_frame start_frame;
};

static struct task_stack stacks[TASK_COUNT] __attribute__((aligned(16)));
static struct context_frame *saved_frame[TASK_COUNT];
static unsigned current_task;
static uint64_t deadline;
static volatile uint32_t tick_count;

extern void timer_trap(void);
extern void start_first_task(struct context_frame *frame) __attribute__((noreturn));

static void uart_puts(const char *text)
{
    while (*text) {
        while (UART_STATUS & UART_TX_FULL) {
        }
        UART_TX = (uint8_t)*text++;
    }
}

static uint64_t read_time(void)
{
    uint32_t high, low;
    do {
        high = MTIME_HIGH;
        low = MTIME_LOW;
    } while (high != MTIME_HIGH);
    return ((uint64_t)high << 32) | low;
}

static void set_compare(uint64_t time)
{
    // 下位・上位ワードの更新途中で過去の比較値を作らない順序。
    MTIMECMP_LOW = UINT32_MAX;
    MTIMECMP_HIGH = (uint32_t)(time >> 32);
    MTIMECMP_LOW = (uint32_t)time;
}

struct context_frame *timer_schedule(struct context_frame *frame)
{
    uint32_t cause;
    __asm__ volatile ("csrr %0, mcause" : "=r"(cause));
    if (cause != 0x80000007u) {
        uart_puts("UNEXPECTED TRAP\r\n");
        for (;;) {
        }
    }

    uint64_t now = read_time();
    deadline += TIMER_PERIOD_CYCLES;
    if (deadline <= now)
        deadline = now + TIMER_PERIOD_CYCLES;
    set_compare(deadline);

    saved_frame[current_task] = frame;
    current_task++;
    if (current_task == TASK_COUNT)
        current_task = 0;
    tick_count++;
    return saved_frame[current_task];
}

static void run_task(const char *name)
{
    for (;;) {
        // UARTの1行が混ざらないよう、送信の間だけ割り込みを保留する。
        __asm__ volatile ("csrci mstatus, 8" ::: "memory");
        uint32_t previous_tick = tick_count;
        uart_puts(name);
        __asm__ volatile ("csrsi mstatus, 8" ::: "memory");

        // 実行権を譲る呼び出しは行わず、タイマー割り込みでプリエンプトされる。
        while (tick_count == previous_tick) {
        }
    }
}

void task1(void) { run_task("TASK A\r\n"); }
void task2(void) { run_task("TASK B\r\n"); }
void task3(void) { run_task("TASK C\r\n"); }

int main(void)
{
    void (*const task_entry[TASK_COUNT])(void) = { task1, task2, task3 };
    for (unsigned i = 0; i < TASK_COUNT; ++i) {
        struct context_frame *frame = &stacks[i].start_frame;
        frame->mepc = (uintptr_t)task_entry[i];
        frame->registers[1] = (uintptr_t)frame + sizeof(*frame); // x2 (sp)
        saved_frame[i] = frame;
    }

    uart_puts("TIMER TASKS\r\n");
    __asm__ volatile ("csrw mtvec, %0" :: "r"(timer_trap) : "memory");
    deadline = read_time() + TIMER_PERIOD_CYCLES;
    set_compare(deadline);
    __asm__ volatile ("csrs mie, %0" :: "r"(0x80u) : "memory"); // MTIE
    start_first_task(saved_frame[0]);
}
