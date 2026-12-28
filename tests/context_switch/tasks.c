/* Exercise the actual switch_context/load_context in CPU10/soft/start.S. */
extern void switch_context(unsigned *next, unsigned *current);
extern void load_context(unsigned *next);
static unsigned stack1[128] __attribute__((aligned(16)));
static unsigned stack2[128] __attribute__((aligned(16)));
static unsigned sp1, sp2, main_sp;
volatile unsigned count1, count2, task_done;
static void task1(void)
{
    volatile unsigned local = 0x12340000;
    for (unsigned i=0;i<10;i++) {
        local += 3;
        count1++;
        switch_context(&sp2,&sp1);
        if (local != 0x12340000+3*(i+1)) { task_done=1; for(;;) {} }
    }
    task_done = (count1==10 && count2==10) ? 0x600dcafe : 2;
    load_context(&main_sp);
    for(;;) {}
}
static void task2(void)
{
    volatile unsigned local = 0xabcd0000;
    for (unsigned i=0;i<10;i++) {
        local += 7;
        count2++;
        switch_context(&sp1,&sp2);
        if (local != 0xabcd0000+7*(i+1)) { task_done=3; for(;;) {} }
    }
    task_done=4;
    for(;;) {}
}
int main(void)
{
    /* Fresh context frames match the 13 words restored by load_context. */
    unsigned *frame1=&stack1[128-13], *frame2=&stack2[128-13];
    for(unsigned i=0;i<13;i++) { frame1[i]=0; frame2[i]=0; }
    frame1[12]=(unsigned)task1;
    frame2[12]=(unsigned)task2;
    sp1=(unsigned)frame1; sp2=(unsigned)frame2;
    count1=0; count2=0; task_done=0;
    switch_context(&sp1,&main_sp);
    return task_done==0x600dcafe ? 255 : 0;
}
