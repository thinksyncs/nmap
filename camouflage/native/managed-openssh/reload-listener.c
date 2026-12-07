/* Signal the enrolled sshd listener via a pidfd, never via an unchecked PID. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

#define SSHD "/usr/sbin/sshd"

/* OpenSSH's listener sets its process title to the saved argv plus its status.
 * Reject other daemons and flags that could override the enrolled config. */
static bool listener_title(char *title, const char *config)
{
    const char prefix[] = "sshd: " SSHD " ";
    char *p = title;
    bool found = false;
    size_t len = strlen(config);
    if (strncmp(p, prefix, sizeof(prefix) - 1) != 0)
        return false;
    p += sizeof(prefix) - 1;
    while (*p == '-') {
        if (strncmp(p, "-f ", 3) == 0) {
            p += 3;
            if (found || strncmp(p, config, len) != 0 || p[len] != ' ')
                return false;
            p += len + 1;
            found = true;
        } else {
            size_t flags = strspn(++p, "46Deq");
            if (flags == 0 || p[flags] != ' ')
                return false;
            p += flags + 1;
        }
    }
    return found && strncmp(p, "[listener]", 10) == 0;
}

static int same_executable(int procdir, const struct stat *current)
{
    struct stat exe;
    if (fstatat(procdir, "exe", &exe, 0) == -1)
        return -1;
    return exe.st_dev == current->st_dev && exe.st_ino == current->st_ino;
}

int main(int argc, char **argv)
{
    if (argc != 4 || (strcmp(argv[1], "--reload") && strcmp(argv[1], "--check")))
        return 2;
    char *end;
    errno = 0;
    long number = strtol(argv[3], &end, 10);
    if (errno || *end || number <= 1 || number > INT_MAX)
        return 2;
    int pidfd = syscall(SYS_pidfd_open, (pid_t)number, 0);
    if (pidfd < 0) {
        perror("Cannot open enrolled listener PID");
        return 1;
    }
    char procpath[64], exe[PATH_MAX], title[4096];
    snprintf(procpath, sizeof(procpath), "/proc/%ld", number);
    int procdir = open(procpath, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    struct stat owner, current;
    if (procdir < 0 || fstat(procdir, &owner) != 0 || owner.st_uid != 0 ||
        stat(SSHD, &current) != 0) {
        fprintf(stderr, "%s: cannot verify root listener PID %ld.\n", argv[2], number);
        return 1;
    }
    ssize_t n = readlinkat(procdir, "exe", exe, sizeof(exe) - 1);
    if (n < 0)
        return perror("Cannot identify enrolled listener executable"), 1;
    exe[n] = '\0';
    int cmd = openat(procdir, "cmdline", O_RDONLY | O_CLOEXEC);
    if (cmd < 0 || (n = read(cmd, title, sizeof(title) - 1)) <= 0)
        return perror("Cannot read enrolled listener command"), 1;
    title[n] = '\0';
    if ((strcmp(exe, SSHD) && strcmp(exe, SSHD " (deleted)")) ||
        !listener_title(title, argv[2])) {
        fprintf(stderr, "%s: PID %ld is not its dedicated sshd listener.\n", argv[2], number);
        return 1;
    }
    int same = same_executable(procdir, &current);
    if (same < 0)
        return perror("Cannot verify enrolled sshd binary"), 1;
    if (same || !strcmp(argv[1], "--check")) {
        fprintf(stderr, "%s: enrolled PID %ld, %s OpenSSH listener.\n", argv[2], number,
            same ? "current" : "outdated");
        return !same;
    }
    if (syscall(SYS_pidfd_send_signal, pidfd, SIGHUP, NULL, 0) != 0)
        return perror("Cannot re-exec enrolled listener"), 1;
    struct pollfd alive = { .fd = pidfd, .events = POLLIN };
    for (int i = 0; i < 100; i++) {
        if (poll(&alive, 1, 50) != 0)
            break;
        if (same_executable(procdir, &current) == 1) {
            fprintf(stderr, "%s: PID %ld re-executed the installed OpenSSH listener.\n", argv[2], number);
            return 0;
        }
    }
    fprintf(stderr, "%s: reload signalled but new listener executable not confirmed for PID %ld.\n", argv[2], number);
    return 1;
}
