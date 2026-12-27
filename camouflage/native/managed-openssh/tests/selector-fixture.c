// SPDX-License-Identifier: BSD-2-Clause
// Link only into the test selector. Keep the spawn actions, pipe, SHA-256,
// fexecve and exit status handling real, but never launch dpkg-query or SSH.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int __real_posix_spawn(pid_t *, const char *, const posix_spawn_file_actions_t *,
    const posix_spawnattr_t *, char *const [], char *const []);
int __real_open(const char *, int, ...);
ssize_t __real_read(int, void *, size_t);
int __real_execv(const char *, char *const []);

static unsigned query;
static int querying;

static int scenario(const char *name)
{
    return strcmp(getenv("SCENARIO"), name) == 0;
}

int __wrap_posix_spawn(pid_t *pid, const char *path,
    const posix_spawn_file_actions_t *actions, const posix_spawnattr_t *attrs,
    char *const argv[], char *const env[])
{
    if (strcmp(path, "/usr/bin/dpkg-query") != 0)
        abort();
    query++;
    querying = 1;
    return __real_posix_spawn(pid, "./query", actions, attrs, argv, env);
}

ssize_t __wrap_read(int fd, void *buf, size_t size)
{
    ssize_t n = __real_read(fd, buf, size);
    if (querying && n == 0) {
        // Deliver the exact expected bytes before erroring on the EOF read.
        querying = 0;
        if (scenario("eintr"))
            return errno = EINTR, -1;
        if ((query == 1 && scenario("first-eio")) ||
            (query == 2 && scenario("last-eio")))
            return errno = EIO, -1;
    }
    return n;
}

int __wrap_open(const char *path, int flags, ...)
{
    if (query != 1)
        abort(); // The first version check must precede all file checks.
    if (strcmp(path, "stock") == 0)
        return __real_open(path, flags);
    if (strcmp(path, "/usr/lib/service-camouflage/openssh/qualified/marker") != 0)
        abort();
    // Same binary bytes, new Debian revision while verifying the payload.
    if (scenario("drift") && rename("replacement", "reply") != 0)
        abort();
    return __real_open("marker", flags);
}

int __wrap_execv(const char *path, char *const argv[])
{
    if (strcmp(path, "/usr/lib/openssh/sshd-session") != 0)
        abort();
    return __real_execv("./fallback", argv);
}
