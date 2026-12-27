// SPDX-License-Identifier: BSD-2-Clause
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <openssl/evp.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static const char qualified[] = "/usr/lib/service-camouflage/openssh/qualified/" PROGRAM;

// dpkg can publish identical executable bytes in a different package revision.
// Ask dpkg about its native database, including pending status updates. No SSH
// socket or monitor channel may be exposed to the package query subprocess.
static bool version_matches(void)
{
    static const char expected[] = "installed ok " VERSION;
    char *args[] = {"dpkg-query", "--root=/", "-W",
        "-f=${db:Status-Status} ${db:Status-Eflag} ${Version}", PACKAGE, NULL};
    char *env[] = {"LC_ALL=C", "PATH=/usr/bin:/bin", NULL};
    posix_spawn_file_actions_t files;
    int ends[2], status;
    pid_t pid;
    // Callers can inherit an ignored SIGCHLD. waitpid then cannot report
    // dpkg-query's exit status. Restore the caller's disposition after use.
    struct sigaction old_chld, normal_chld = {.sa_handler = SIG_DFL};
    sigemptyset(&normal_chld.sa_mask);
    if (pipe2(ends, O_CLOEXEC) == -1)
        return false;
    if (sigaction(SIGCHLD, &normal_chld, &old_chld) == -1) {
        close(ends[0]);
        close(ends[1]);
        return false;
    }
    bool started = false;
    if (posix_spawn_file_actions_init(&files) == 0) {
        started = posix_spawn_file_actions_adddup2(&files, ends[1], STDOUT_FILENO) == 0 &&
            posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0 &&
            posix_spawn_file_actions_addopen(&files, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 &&
            posix_spawn_file_actions_addclosefrom_np(&files, 3) == 0 &&
            posix_spawn(&pid, "/usr/bin/dpkg-query", &files, NULL, args, env) == 0;
        posix_spawn_file_actions_destroy(&files);
    }
    close(ends[1]);
    size_t used = 0;
    bool eof = false;
    char output[sizeof(expected)];
    while (started && used < sizeof(output)) {
        ssize_t n = read(ends[0], output + used, sizeof(output) - used);
        if (n == -1 && errno == EINTR)
            continue;
        if (n <= 0) {
            eof = n == 0;
            break;
        }
        used += (size_t)n;
    }
    close(ends[0]);
    pid_t waited = -1;
    if (started) {
        do {
            waited = waitpid(pid, &status, 0);
        } while (waited == -1 && errno == EINTR);
    }
    return sigaction(SIGCHLD, &old_chld, NULL) == 0 && waited != -1 &&
        WIFEXITED(status) && WEXITSTATUS(status) == 0 &&
        eof && used == sizeof(expected) - 1 && memcmp(output, expected, used) == 0;
}

// Return the actual verified file descriptor: a concurrent package replacement
// must never substitute different bytes between checking and executing a worker.
static int open_verified(const char *path, const char *expected)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd == -1)
        return -1;
    struct stat st;
    EVP_MD_CTX *hash = EVP_MD_CTX_new();
    bool ok = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && hash != NULL &&
        EVP_DigestInit_ex(hash, EVP_sha256(), NULL) == 1;
    unsigned char buffer[32768], digest[EVP_MAX_MD_SIZE];
    while (ok) {
        ssize_t n = read(fd, buffer, sizeof(buffer));
        if (n == 0)
            break;
        if (n < 0 && errno == EINTR)
            continue;
        ok = n > 0 && EVP_DigestUpdate(hash, buffer, (size_t)n) == 1;
    }
    unsigned int length;
    ok = ok && EVP_DigestFinal_ex(hash, digest, &length) == 1 && length == 32;
    EVP_MD_CTX_free(hash);
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; ok && i < 32; i++)
        ok = expected[2*i] == hex[digest[i] >> 4] && expected[2*i + 1] == hex[digest[i] & 15];
    if (ok)
        return fd;
    close(fd);
    return -1;
}

int main(int argc, char **argv)
{
    (void)argc;
    if (version_matches()) {
        bool match = true;
        for (size_t i = 0; i < sizeof(stock_files)/sizeof(stock_files[0]); i++) {
            int fd = open_verified(stock_files[i].path, stock_files[i].digest);
            if (fd == -1) {
                match = false;
                break;
            }
            close(fd);
        }
        if (match) {
            int fd = open_verified(qualified, QUALIFIED_DIGEST);
            if (fd != -1) {
                // dpkg may have changed revisions while we hashed the files,
                // even if their bytes match. Recheck with the worker pinned.
                if (version_matches())
                    fexecve(fd, argv, environ);
                close(fd);
            }
        }
    }
#ifdef ROLE_server
    execv("/usr/lib/openssh/sshd-session", argv);
    perror("Cannot start Debian's sshd-session");
#else
    fputs("ssh-managed: no qualified managed client for this OpenSSH installation. "
          "Use /usr/bin/ssh with a stock client configuration for a confirmed stock server, "
          "or install the managed client qualified for this Debian version.\n", stderr);
#endif
    return 255;
}
