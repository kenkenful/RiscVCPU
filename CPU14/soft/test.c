#define UART_BASE        0x40600000u
#define UART_TX_ADDR     (UART_BASE + 0x04u)
#define UART_STATUS_ADDR (UART_BASE + 0x08u)
#define UART_TX_FULL     (1u << 3)

int fib(int n);
int add(int a, int b);
void print(int value);

// AXI UART Liteの送信FIFOに空きができるまで待ち、1文字を書き込みます。
static void uart_putc(char c)
{
    while (*(volatile unsigned int *)UART_STATUS_ADDR & UART_TX_FULL) {
    }
    *(volatile unsigned int *)UART_TX_ADDR = (unsigned char)c;
}

// 整数を10進数の文字列に変換して送信します。0と負数にも対応します。
void print(int value)
{
    char digits[10];
    unsigned int number = (unsigned int)value;
    int count = 0;

    if (value < 0) {
        uart_putc('-');
        // unsignedで計算することで、最小の負数も扱えます。
        number = 0u - number;
    }

    do {
        digits[count++] = (char)('0' + number % 10u);
        number /= 10u;
    } while (number != 0u);

    // 下位桁から保存した文字を逆順に送信します。
    while (count > 0) {
        uart_putc(digits[--count]);
    }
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

int main(void)
{
    if (!ddr_test()) {
        uart_puts("DDR FAIL\r\n");
        return 1;
    }
    uart_puts("DDR OK\r\n");
    int num = fib(10);

    print(num);
    uart_putc('\r');
    uart_putc('\n');
    return 0;
}

int add(int a, int b)
{
    return a + b;
}

// 元の定義を維持します。fib(0)=1、fib(1)=1なのでfib(10)=89です。
int fib(int n)
{
    if (n <= 1) return 1;
    return fib(n - 1) + fib(n - 2);
}
