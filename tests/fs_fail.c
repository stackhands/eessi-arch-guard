/* Trace the root process and fail one file system call.

   Usage:
     fs_fail ERRNO OP NTH NEEDLE -- argv...

   OP is open, write, close or fsync. NTH is the 1-based call of that OP
   whose path contains NEEDLE. A write, close or fsync is named by the
   path its descriptor was opened with. An open, write or fsync is not
   made: it returns -ERRNO instead. A close is made, because Linux frees
   the descriptor whatever close returns, and then returns -ERRNO, as
   NFS reports a lost write. ERRNO is injected once. Only the root
   process is traced, so the programs it starts run as they are.
*/
#define _GNU_SOURCE
#include <elf.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__x86_64__)
typedef struct user_regs_struct regs_t;
#define REG_NR(r) ((long)(r)->orig_rax)
#define REG_A0(r) ((r)->rdi)
#define REG_A1(r) ((r)->rsi)
#define REG_RET(r) ((r)->rax)
#elif defined(__aarch64__)
typedef struct user_regs_struct regs_t;
#define REG_NR(r) ((long)(r)->regs[8])
#define REG_A0(r) ((r)->regs[0])
#define REG_A1(r) ((r)->regs[1])
#define REG_RET(r) ((r)->regs[0])
#ifndef NT_ARM_SYSTEM_CALL
#define NT_ARM_SYSTEM_CALL 0x404
#endif
#else
#error "fs_fail supports x86_64 and aarch64 Linux only"
#endif

#ifdef SYS_open
#define N_OPEN SYS_open
#else
#define N_OPEN (-1)
#endif
#ifdef SYS_openat2
#define N_OPENAT2 SYS_openat2
#else
#define N_OPENAT2 437
#endif
#ifdef SYS_pwritev2
#define N_PWRITEV2 SYS_pwritev2
#else
#define N_PWRITEV2 (-1)
#endif
#ifdef SYS_dup2
#define N_DUP2 SYS_dup2
#else
#define N_DUP2 (-1)
#endif

enum { OP_NONE = 0, OP_OPEN, OP_WRITE, OP_CLOSE, OP_FSYNC };
enum { FDMAX = 256, PATHMAX = 768 };

static int fail_errno, op, nth, seen, fired;
static const char *needle;
static int fds[FDMAX];
static char paths[FDMAX][PATHMAX];
static int nfds;

static int get_regs(pid_t pid, regs_t *regs) {
    struct iovec iov = {regs, sizeof *regs};
    return ptrace(PTRACE_GETREGSET, pid, (void *)NT_PRSTATUS, &iov);
}

static int set_regs(pid_t pid, regs_t *regs) {
    struct iovec iov = {regs, sizeof *regs};
    return ptrace(PTRACE_SETREGSET, pid, (void *)NT_PRSTATUS, &iov);
}

static int poison_syscall(pid_t pid, regs_t *regs) {
#if defined(__x86_64__)
    regs->orig_rax = SYS_getpid;
    return set_regs(pid, regs);
#else
    (void)regs;
    int nr = SYS_getpid;
    struct iovec iov = {&nr, sizeof nr};
    return ptrace(PTRACE_SETREGSET, pid, (void *)NT_ARM_SYSTEM_CALL, &iov);
#endif
}

static int read_str(pid_t pid, unsigned long addr, char *buf, size_t n) {
    struct iovec local = {buf, n};
    struct iovec remote = {(void *)addr, n};
    memset(buf, 0, n);
    if (process_vm_readv(pid, &local, 1, &remote, 1, 0) <= 0) return -1;
    buf[n - 1] = 0;
    return 0;
}

static int fd_slot(int fd) {
    for (int i = 0; i < nfds; i++) if (fds[i] == fd) return i;
    return -1;
}

static void remember(int fd, const char *path) {
    if (fd < 0) return;
    int s = fd_slot(fd);
    if (s < 0) {
        if (nfds >= FDMAX) return;
        s = nfds++;
        fds[s] = fd;
    }
    if (paths[s] == path) return;
    snprintf(paths[s], sizeof paths[s], "%s", path);
}

static void forget(int fd) {
    int s = fd_slot(fd);
    if (s < 0) return;
    fds[s] = fds[nfds - 1];
    memcpy(paths[s], paths[nfds - 1], sizeof paths[s]);
    nfds--;
}

static const char *path_of(int fd) {
    int s = fd_slot(fd);
    return s < 0 ? NULL : paths[s];
}

static int class_of(long nr) {
    if (nr == N_OPEN || nr == SYS_openat || nr == N_OPENAT2) return OP_OPEN;
    if (nr == SYS_write || nr == SYS_pwrite64 || nr == SYS_writev ||
        nr == SYS_pwritev || nr == N_PWRITEV2) return OP_WRITE;
    if (nr == SYS_close) return OP_CLOSE;
    if (nr == SYS_fsync || nr == SYS_fdatasync) return OP_FSYNC;
    return OP_NONE;
}

/* The path an open names: relative to its directory descriptor, or to the
   working directory of the process for AT_FDCWD. */
static void open_path(pid_t pid, long nr, const regs_t *regs, char *out) {
    char raw[PATHMAX];
    int dirfd = -100;
    unsigned long p = nr == N_OPEN ? REG_A0(regs) : REG_A1(regs);
    if (nr != N_OPEN) dirfd = (int)REG_A0(regs);
    out[0] = 0;
    if (read_str(pid, p, raw, sizeof raw) < 0 || !raw[0]) return;
    if (raw[0] == '/') {
        snprintf(out, PATHMAX, "%s", raw);
        return;
    }
    char base[PATHMAX];
    base[0] = 0;
    if (dirfd == -100) {
        char link[64];
        snprintf(link, sizeof link, "/proc/%d/cwd", (int)pid);
        ssize_t n = readlink(link, base, sizeof base - 1);
        base[n > 0 ? n : 0] = 0;
    } else if (path_of(dirfd)) {
        snprintf(base, sizeof base, "%s", path_of(dirfd));
    }
    int n = base[0] ? snprintf(out, PATHMAX, "%s/%s", base, raw)
                    : snprintf(out, PATHMAX, "%s", raw);
    /* A join that snprintf cuts short names nothing, so that a needle
       cannot match the part that fit. Only the join is checked: read_str
       cuts a longer path to PATHMAX - 1 bytes without saying so. */
    if (n < 0 || n >= PATHMAX) out[0] = 0;
}

int main(int argc, char **argv) {
    if (argc < 7 || strcmp(argv[5], "--") != 0) return 2;
    fail_errno = atoi(argv[1]);
    op = !strcmp(argv[2], "open") ? OP_OPEN :
         !strcmp(argv[2], "write") ? OP_WRITE :
         !strcmp(argv[2], "close") ? OP_CLOSE :
         !strcmp(argv[2], "fsync") ? OP_FSYNC : OP_NONE;
    nth = atoi(argv[3]);
    needle = argv[4];
    if (fail_errno <= 0 || op == OP_NONE || nth < 1 || !needle[0]) return 2;

    pid_t pid = fork();
    if (pid < 0) return 1;
    if (pid == 0) {
        if (ptrace(PTRACE_TRACEME, 0, 0, 0) < 0) _exit(126);
        raise(SIGSTOP);
        execvp(argv[6], argv + 6);
        _exit(127);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return 1;
    }
    if (ptrace(PTRACE_SETOPTIONS, pid, 0, PTRACE_O_TRACESYSGOOD | PTRACE_O_EXITKILL) < 0) return 1;
    if (ptrace(PTRACE_SYSCALL, pid, 0, 0) < 0) return 1;

    int entering = 1;
    int poisoned = 0;
    int failing = 0;
    long entry_nr = -1;
    int entry_a0 = -1;
    char opened[PATHMAX];
    opened[0] = 0;
    for (;;) {
        while (waitpid(pid, &status, 0) < 0) {
            if (errno == EINTR) continue;
            return errno == ECHILD ? 0 : 1;
        }
        if (WIFEXITED(status)) return WEXITSTATUS(status);
        if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
        if (!WIFSTOPPED(status)) continue;
        int sig = WSTOPSIG(status);
        if (sig != (SIGTRAP | 0x80)) {
            if (ptrace(PTRACE_SYSCALL, pid, 0, sig == SIGTRAP ? 0 : sig) < 0) return 1;
            continue;
        }
        regs_t regs;
        if (get_regs(pid, &regs) < 0) return 1;
        if (entering) {
            entry_nr = REG_NR(&regs);
            entry_a0 = (int)REG_A0(&regs);
            poisoned = failing = 0;
            opened[0] = 0;
            int cls = class_of(entry_nr);
            const char *named = NULL;
            if (cls == OP_OPEN) {
                open_path(pid, entry_nr, &regs, opened);
                named = opened;
            } else if (cls != OP_NONE) {
                named = path_of(entry_a0);
            }
            if (!fired && cls == op && named && strstr(named, needle) && ++seen == nth) {
                fired = 1;
                if (cls == OP_CLOSE) {
                    failing = 1;
                } else {
                    if (poison_syscall(pid, &regs) < 0) return 1;
                    poisoned = 1;
                }
            }
            if (cls == OP_CLOSE) forget(entry_a0);
            entering = 0;
        } else {
            long ret = (long)REG_RET(&regs);
            if (poisoned || failing) {
                REG_RET(&regs) = (unsigned long)(-fail_errno);
                if (set_regs(pid, &regs) < 0) return 1;
            } else if (class_of(entry_nr) == OP_OPEN && ret >= 0 && opened[0]) {
                remember((int)ret, opened);
            } else if ((entry_nr == SYS_dup || entry_nr == N_DUP2 || entry_nr == SYS_dup3) && ret >= 0) {
                const char *p = path_of(entry_a0);
                if (p && (int)ret != entry_a0) {
                    char copy[PATHMAX];
                    snprintf(copy, sizeof copy, "%s", p);
                    remember((int)ret, copy);
                }
            }
            entering = 1;
        }
        if (ptrace(PTRACE_SYSCALL, pid, 0, 0) < 0) return 1;
    }
}
