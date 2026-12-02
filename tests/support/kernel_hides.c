// Answers in the kernel's place: not permitted. Loaded by DYLD_INSERT_LIBRARIES.
#include <errno.h>
#include <libproc.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int hides(const char *what) {
    const char *hidden = getenv("KERNEL_HIDES");
    return hidden && strcmp(hidden, what) == 0;
}
static int refused(void) { errno = EPERM; return 0; }

static int list(void *buffer, int size) {
    return hides("list") ? refused() : proc_listallpids(buffer, size);
}
static int info(int pid, int flavor, uint64_t arg, void *buffer, int size) {
    if (pid != getpid()) {
        if (hides("others")) return refused();
        if (hides("descriptors") && flavor == PROC_PIDLISTFDS) return refused();
    }
    return proc_pidinfo(pid, flavor, arg, buffer, size);
}
static int descriptor(int pid, int fd, int flavor, void *buffer, int size) {
    if (hides("sockets") && pid != getpid()) return refused();
    return proc_pidfdinfo(pid, fd, flavor, buffer, size);
}

#define INTERPOSE(with, what) \
    __attribute__((used)) static struct { const void *a, *b; } interpose_##what \
        __attribute__((section("__DATA,__interpose"))) = {(const void *)with, (const void *)what};
INTERPOSE(list, proc_listallpids)
INTERPOSE(info, proc_pidinfo)
INTERPOSE(descriptor, proc_pidfdinfo)
