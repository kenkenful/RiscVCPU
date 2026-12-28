#include <stdint.h>

extern void EnableTimer(void);
extern void EnableInt(void);
extern void DisableInt(void);
extern void trap_vectors(void);
extern void SetTrapVectors(unsigned long);

static volatile uint32_t * const mtime = (volatile uint32_t *)0x20000020;
static volatile uint32_t * const mtimecmp = (volatile uint32_t *)0x20000040;
volatile uint32_t fib_result;
volatile uint32_t timer_count;

static uint64_t read_time(void)
{
    uint32_t hi, lo, again;
    do { hi = mtime[1]; lo = mtime[0]; again = mtime[1]; } while (hi != again);
    return ((uint64_t)hi << 32) | lo;
}
static void set_compare(uint64_t value)
{
    mtimecmp[0] = UINT32_MAX;
    mtimecmp[1] = (uint32_t)(value >> 32);
    mtimecmp[0] = (uint32_t)value;
}
__attribute__((noinline)) int fib(int n)
{
    if (n <= 1) return 1;
    return fib(n-1) + fib(n-2);
}
int Timer(void)
{
    set_compare(read_time() + 1000);
    timer_count++;
    return fib(3);
}
int main(void)
{
    DisableInt();
    mtime[0] = 100;
    mtime[1] = 0;
    SetTrapVectors((unsigned long)trap_vectors | 1U);
    set_compare(read_time() + 1000);
    EnableTimer();
    EnableInt();
    fib_result = fib(10);
    DisableInt();
    return fib_result == 89 ? 0xff : 0;
}
