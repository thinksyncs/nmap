/* Local integration client. All key material and the host pin are explicit. */
#include <arpa/inet.h>
#include <libssh2.h>
#include <libssh2_sftp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int transfer(LIBSSH2_SESSION *session, const char *path, const char *local, int verify) {
    char block[8192], received[sizeof(block)];
    LIBSSH2_SFTP *sftp = libssh2_sftp_init(session);
    FILE *source = fopen(local, "rb");
    if (!sftp || !source) return 1;
    LIBSSH2_SFTP_HANDLE *handle = libssh2_sftp_open(sftp, path,
        verify ? LIBSSH2_FXF_READ : LIBSSH2_FXF_CREAT | LIBSSH2_FXF_WRITE | LIBSSH2_FXF_TRUNC, 0600);
    if (!handle) return 1;
    size_t n;
    while ((n = fread(block, 1, sizeof(block), source))) {
        size_t offset = 0;
        while (offset < n) {
            ssize_t done = verify ? libssh2_sftp_read(handle, received + offset, n - offset)
                                  : libssh2_sftp_write(handle, block + offset, n - offset);
            if (done <= 0) return 1;
            offset += (size_t)done;
        }
        if (verify && memcmp(received, block, n)) return 1;
    }
    if (ferror(source) || (verify && libssh2_sftp_read(handle, received, 1) != 0)) return 1;
    fclose(source);
    if (libssh2_sftp_close(handle)) return 1;
    return libssh2_sftp_shutdown(sftp) != 0;
}

int main(int argc, char **argv) {
    int wait_exec = argc == 7 && strcmp(argv[6], "wait-exec") == 0;
    if ((argc != 6 && argc != 9 && !wait_exec) || libssh2_init(0) != 0) return 1;
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons(atoi(argv[1])),
                               .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    LIBSSH2_SESSION *session = libssh2_session_init();
    if (!session || fd < 0 || connect(fd, (void *)&addr, sizeof(addr)) != 0) return 1;
    libssh2_session_set_timeout(session, 5000);
    if (libssh2_session_handshake(session, fd) != 0) return 1;
    unsigned char pin[1024];
    size_t len;
    const char *actual = libssh2_session_hostkey(session, &len, NULL);
    FILE *file = fopen(argv[5], "rb");
    if (!file || !actual || len > sizeof(pin)) return 1;
    size_t n = fread(pin, 1, sizeof(pin), file);
    fclose(file);
    if (len != n || memcmp(actual, pin, n)) return 2;
    if (libssh2_userauth_publickey_fromfile(session, argv[2], argv[3], argv[4], NULL)) return 3;
    if (argc == 9) {
        if (transfer(session, argv[7], argv[8], strcmp(argv[6], "read") == 0)) return 1;
    } else {
        LIBSSH2_CHANNEL *chan = libssh2_channel_open_session(session);
        if (!chan) return 1;
        if (wait_exec) {
            /* Signal that authentication and channel opening succeeded before the reload. */
            const char *ident = libssh2_session_banner_get(session);
            if (!ident || printf("%.*s\n", (int)strcspn(ident, "\r\n"), ident) < 0 ||
                fflush(stdout) != 0 || getchar() != '\n') return 1;
        }
        if (libssh2_channel_exec(chan, "printf ready")) return 1;
        char out[64];
        ssize_t count;
        while ((count = libssh2_channel_read(chan, out, sizeof(out))) > 0)
            if (fwrite(out, 1, count, stdout) != (size_t)count) return 1;
        if (count < 0 || libssh2_channel_close(chan) || libssh2_channel_get_exit_status(chan)) return 1;
        libssh2_channel_free(chan);
    }
    libssh2_session_disconnect(session, "done");
    libssh2_session_free(session);
    close(fd);
    libssh2_exit();
    return 0;
}
