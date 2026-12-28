/* Standard sequence: F(0)=0, F(1)=1. Keep calls recursive at every optimization level. */
__attribute__((noinline)) unsigned fib(unsigned n)
{
    if (n < 2) return n;
    volatile unsigned left = fib(n - 1);
    return left + fib(n - 2);
}
volatile unsigned results[13];
volatile unsigned done;
void main(void)
{
    for (unsigned n = 0; n <= 12; ++n)
        results[n] = fib(n);
    done = 0x600dcafe;
    for (;;) __asm__ volatile ("nop");
}
