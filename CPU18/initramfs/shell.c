/* Small PID 1 shell for the RV32 Linux console. */
#include <asm-generic/unistd.h>

#define AT_FDCWD (-100)
#define O_DIRECTORY 00200000
#define EINTR 4

static long syscall3(long number, long first, long second, long third)
{
    register long a0 asm("a0") = first;
    register long a1 asm("a1") = second;
    register long a2 asm("a2") = third;
    register long a7 asm("a7") = number;

    asm volatile ("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return a0;
}

static void write_all(const char *buffer, long length)
{
    while (length > 0) {
        long count = syscall3(__NR_write, 1, (long)buffer, length);
        if (count == -EINTR)
            continue;
        if (count <= 0)
            return;
        buffer += count;
        length -= count;
    }
}

static void print(const char *text)
{
    const char *end = text;
    while (*end)
        ++end;
    write_all(text, end - text);
}

static int equal(const char *left, const char *right)
{
    while (*left && *left == *right) {
        ++left;
        ++right;
    }
    return *left == *right;
}

static long read_retry(long fd, char *buffer, long length)
{
    long result;
    do {
        result = syscall3(__NR_read, fd, (long)buffer, length);
    } while (result == -EINTR);
    return result;
}

static void cat(const char *path)
{
    char buffer[256];
    long fd = syscall3(__NR_openat, AT_FDCWD, (long)path, 0);
    if (fd < 0) {
        print("cat: cannot open file\n");
        return;
    }

    long count;
    while ((count = read_retry(fd, buffer, sizeof(buffer))) > 0)
        write_all(buffer, count);
    if (count < 0)
        print("cat: read failed\n");
    syscall3(__NR_close, fd, 0, 0);
}

struct linux_dirent64 {
    unsigned long long inode;
    long long offset;
    unsigned short record_length;
    unsigned char type;
    char name[];
};

static void list(const char *path)
{
    char buffer[512] __attribute__((aligned(8)));
    long fd = syscall3(__NR_openat, AT_FDCWD, (long)path, O_DIRECTORY);
    if (fd < 0) {
        print("ls: cannot open directory\n");
        return;
    }

    long count;
    while ((count = syscall3(__NR_getdents64, fd, (long)buffer, sizeof(buffer))) > 0) {
        for (long position = 0; position < count;) {
            const struct linux_dirent64 *entry = (const void *)(buffer + position);
            print(entry->name);
            print("\n");
            position += entry->record_length;
        }
    }
    if (count < 0)
        print("ls: read failed\n");
    syscall3(__NR_close, fd, 0, 0);
}

static int space(char c)
{
    return c == ' ' || c == '\t';
}

static void run(char *command)
{
    char *argument;
    while (space(*command))
        ++command;

    argument = command;
    while (*argument && !space(*argument))
        ++argument;
    if (*argument)
        *argument++ = '\0';
    while (space(*argument))
        ++argument;

    if (equal(command, "help")) {
        print("help  echo [text]  pwd  cd [dir]  ls [dir]  cat file\n");
    } else if (equal(command, "echo")) {
        print(argument);
        print("\n");
    } else if (equal(command, "pwd")) {
        char buffer[256];
        if (syscall3(__NR_getcwd, (long)buffer, sizeof(buffer), 0) > 0) {
            print(buffer);
            print("\n");
        } else {
            print("pwd: cannot get directory\n");
        }
    } else if (equal(command, "cd")) {
        if (syscall3(__NR_chdir, (long)(*argument ? argument : "/"), 0, 0) < 0)
            print("cd: cannot change directory\n");
    } else if (equal(command, "ls")) {
        list(*argument ? argument : ".");
    } else if (equal(command, "cat")) {
        if (*argument)
            cat(argument);
        else
            print("usage: cat file\n");
    } else if (*command) {
        print("Unknown command. Type help.\n");
    }
}

__attribute__((visibility("hidden")))
void shell_main(void)
{
    char line[256];
    unsigned int length = 0;
    int too_long = 0;

    print("CPU18 shell. Type help.\n");
    print("cpu18# ");
    for (;;) {
        char c;
        long count = read_retry(0, &c, 1);
        if (count < 0) {
            /* Keep PID 1 alive if the console becomes unavailable. */
            const long long delay[2] = {1, 0};
            register long a0 asm("a0") = 1;  /* CLOCK_MONOTONIC */
            register long a1 asm("a1") = 0;
            register long a2 asm("a2") = (long)delay;
            register long a3 asm("a3") = 0;
            register long a7 asm("a7") = __NR_clock_nanosleep_time64;
            asm volatile ("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a7) : "memory");
            continue;
        }
        if (count == 0 || c == '\n' || c == '\r') {
            line[length] = '\0';
            if (too_long)
                print("Command too long.\n");
            else
                run(line);
            length = 0;
            too_long = 0;
            print("cpu18# ");
        } else if (length < sizeof(line) - 1) {
            line[length++] = c;
        } else {
            too_long = 1;
        }
    }
}
