// SPDX-License-Identifier: MIT
/*
 * LD_PRELOAD shim for libcamera's `cam`: make raw captures read what the camera wrote.
 *
 * Why: camss allocates capture buffers with vb2-dma-sg (normal cached pages). libcamera's simple pipeline
 * queues raw-role buffers as V4L2_MEMORY_DMABUF, and for DMABUF queues vb2 skips its own CPU cache sync
 * (videobuf2-core.c: "DMA exporter should take care of cache syncs"): the reader has to bracket its access with
 * DMA_BUF_IOCTL_SYNC. libcamera's software ISP does that; `cam --file` does not, so on arm64 it can read
 * stale CPU cache lines (zeros from the page allocation, or the previous frame in that buffer) in 64-byte blocks.
 *
 * The shim remembers every dma-buf that is mmap()ed and, when write() is called with a pointer inside such a
 * mapping (cam writing a frame to a file), wraps the write in DMA_BUF_IOCTL_SYNC start/end.
 *
 * Env: DMABUF_SYNC=0   keep the bookkeeping but do not sync (A/B control with the same binary)
 *      DMABUF_SYNC_LOG=<file>   append one line at exit: writes seen from dma-buf mappings, syncs done
 *
 * Build: gcc -O2 -shared -fPIC -o dmabuf-sync-shim.so dmabuf-sync-shim.c
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>

#define MAX_MAPS 256

static struct { uintptr_t addr; size_t len; int fd; } maps[MAX_MAPS];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static unsigned long n_maps, n_writes, n_syncs;
static int do_sync = 1;

static int dmabuf_sync(int fd, uint64_t flags)
{
	struct dma_buf_sync s = { .flags = flags };
	int ret;

	do {
		ret = ioctl(fd, DMA_BUF_IOCTL_SYNC, &s);
	} while (ret < 0 && (errno == EINTR || errno == EAGAIN));
	return ret;
}

static void remember(void *p, size_t len, int fd)
{
	char path[40], link[128];
	ssize_t n;
	int d, i;

	/*
	 * dma-bufs show up as "/dmabuf:<name>" or "anon_inode:dmabuf". No test ioctl here: a sync at mmap time
	 * would itself drop the stale cache lines and spoil the DMABUF_SYNC=0 control.
	 */
	snprintf(path, sizeof(path), "/proc/self/fd/%d", fd);
	n = readlink(path, link, sizeof(link) - 1);
	if (n <= 0)
		return;
	link[n] = 0;
	if (!strstr(link, "dmabuf"))
		return;
	d = fcntl(fd, F_DUPFD_CLOEXEC, 3);
	if (d < 0)
		return;

	pthread_mutex_lock(&lock);
	for (i = 0; i < MAX_MAPS; i++) {
		if (!maps[i].len) {
			maps[i].addr = (uintptr_t)p;
			maps[i].len = len;
			maps[i].fd = d;
			n_maps++;
			d = -1;
			break;
		}
	}
	pthread_mutex_unlock(&lock);
	if (d >= 0)
		close(d);
}

void *mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off)
{
	int saved;
	void *p = (void *)syscall(SYS_mmap, addr, len, prot, flags, fd, off);

	if (p != MAP_FAILED && fd >= 0 && (flags & MAP_SHARED)) {
		saved = errno;
		remember(p, len, fd);
		errno = saved;
	}
	return p;
}

void *mmap64(void *addr, size_t len, int prot, int flags, int fd, off_t off)
{
	return mmap(addr, len, prot, flags, fd, off);
}

int munmap(void *addr, size_t len)
{
	int i;

	pthread_mutex_lock(&lock);
	for (i = 0; i < MAX_MAPS; i++) {
		if (maps[i].len && maps[i].addr == (uintptr_t)addr) {
			close(maps[i].fd);
			maps[i].len = 0;
		}
	}
	pthread_mutex_unlock(&lock);
	return syscall(SYS_munmap, addr, len);
}

ssize_t write(int fd, const void *buf, size_t count)
{
	uintptr_t a = (uintptr_t)buf;
	int i, bfd = -1, saved;
	ssize_t ret;

	pthread_mutex_lock(&lock);
	for (i = 0; i < MAX_MAPS; i++) {
		if (maps[i].len && a >= maps[i].addr && a < maps[i].addr + maps[i].len) {
			bfd = maps[i].fd;
			n_writes++;
			break;
		}
	}
	pthread_mutex_unlock(&lock);

	if (bfd >= 0 && do_sync && dmabuf_sync(bfd, DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ) == 0)
		__sync_fetch_and_add(&n_syncs, 1);
	else
		bfd = -1;

	ret = syscall(SYS_write, fd, buf, count);

	if (bfd >= 0) {
		saved = errno;
		dmabuf_sync(bfd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ);
		errno = saved;
	}
	return ret;
}

__attribute__((constructor)) static void shim_init(void)
{
	const char *e = getenv("DMABUF_SYNC");

	if (e && !strcmp(e, "0"))
		do_sync = 0;
}

__attribute__((destructor)) static void shim_exit(void)
{
	const char *path = getenv("DMABUF_SYNC_LOG");
	char line[128];
	int fd, n;

	if (!path)
		return;
	fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
	if (fd < 0)
		return;
	n = snprintf(line, sizeof(line), "dmabuf_maps=%lu dmabuf_writes=%lu syncs=%lu\n", n_maps, n_writes, n_syncs);
	syscall(SYS_write, fd, line, n);
	close(fd);
}
