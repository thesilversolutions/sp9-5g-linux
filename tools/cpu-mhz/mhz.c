#include <stdio.h>
#include <time.h>
/* dependent add chain: 1 cycle per add on Cortex-A78/X1 -> adds/s ~= core clock */
int main(void) {
	struct timespec a, b; unsigned long x = 0, n = 2000000000UL;
	clock_gettime(CLOCK_MONOTONIC, &a);
	for (unsigned long i = 0; i < n / 8; i++)
		__asm__ volatile("add %0,%0,#1\n add %0,%0,#1\n add %0,%0,#1\n add %0,%0,#1\n"
				 "add %0,%0,#1\n add %0,%0,#1\n add %0,%0,#1\n add %0,%0,#1" : "+r"(x));
	clock_gettime(CLOCK_MONOTONIC, &b);
	double t = (b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) / 1e9;
	printf("%.0f MHz (%.2f s)\n", n / t / 1e6, t);
	return 0;
}
