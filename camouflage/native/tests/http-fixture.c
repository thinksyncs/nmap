#define _GNU_SOURCE
/* Local HTTP application fixture with persistent state for package checks. */
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static int bound_socket(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    int reuse = 1;
    if (fd < 0 || setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse)) != 0) {
        perror("socket");
        exit(1);
    }
    struct sockaddr_in address = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
                                  .sin_port = htons(port)};
    if (fd < 0 || bind(fd, (void *)&address, sizeof(address)) != 0) {
        perror("bind");
        exit(1);
    }
    return fd;
}

static int local_port(int fd) {
    struct sockaddr_in address;
    socklen_t size = sizeof(address);
    if (getsockname(fd, (void *)&address, &size) != 0) exit(1);
    return ntohs(address.sin_port);
}

static int valid_bearer(const char *value, const char *token) {
    if (!value) return 0;
    value += strspn(value, " \t");
    if (strncasecmp(value, "Bearer ", 7) != 0) return 0;
    value += 6;
    value += strspn(value, " ");
    size_t length = strcspn(value, " \t");
    const char *tail = value + length;
    return length == strlen(token) && memcmp(value, token, length) == 0 &&
           tail[strspn(tail, " \t")] == '\0';
}

static void serve(int fd, const char *token, const char *state_path) {
    if (listen(fd, 16) != 0) exit(1);
    printf("%d\n", local_port(fd));
    fflush(stdout);
    for (;;) {
        int client = accept(fd, NULL, NULL);
        if (client < 0) {
            if (errno == EINTR) continue;
            exit(1);
        }
        struct timeval timeout = {.tv_sec = 2};
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        char request[8192] = {0};
        size_t size = 0;
        ssize_t n;
        while (size < sizeof(request)-1 &&
               (n = recv(client, request + size, sizeof(request)-1-size, 0)) > 0) {
            size += (size_t)n;
            request[size] = '\0';
            if (strstr(request, "\r\n\r\n")) break;
        }
        char *body_start = strstr(request, "\r\n\r\n");
        if (!body_start) {close(client); continue;}
        body_start += 4;
        char *line_end = strstr(request, "\r\n");
        *line_end = '\0';
        const char *authorization = NULL;
        const char *content_length = NULL;
        int expect_continue = 0;
        for (char *line = line_end + 2; line < body_start - 2; line = line_end + 2) {
            line_end = strstr(line, "\r\n");
            *line_end = '\0';
            char *colon = strchr(line, ':');
            if (!colon) continue;
            *colon = '\0';
            if (strcasecmp(line, "Authorization") == 0) {
                /* Authorization carries a single set of credentials. */
                authorization = authorization ? "" : colon + 1;
            } else if (!content_length && strcasecmp(line, "Content-Length") == 0) {
                content_length = colon + 1;
            } else if (strcasecmp(line, "Expect") == 0) {
                const char *value = colon + 1;
                expect_continue = strcasecmp(value + strspn(value, " \t"), "100-continue") == 0;
            }
        }
        int head = strncmp(request, "HEAD ", 5) == 0;
        int put = strncmp(request, "PUT ", 4) == 0;
        int options = strncmp(request, "OPTIONS ", 8) == 0;
        int state = strstr(request, " /state ") != NULL;
        int authorized = valid_bearer(authorization, token);
        int code = state && !options && !authorized ? 401 : options || put ? 204 : 200;
        size_t length = 0;
        char content[65536];
        if (state && authorized && put) {
            unsigned long declared = content_length ? strtoul(content_length, NULL, 10) : 0;
            if (declared > sizeof(content)) code = 413;
            else {
                size_t received = size - (size_t)(body_start - request);
                if (expect_continue && received < declared) {
                    /* The reload test holds this accepted upload until the new worker is ready. */
                    static const char interim[] = "HTTP/1.1 100 Continue\r\n\r\n";
                    timeout.tv_sec = 15;
                    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
                    if (send(client, interim, sizeof(interim)-1, MSG_NOSIGNAL) != sizeof(interim)-1) {
                        close(client);
                        continue;
                    }
                }
                memcpy(content, body_start, received);
                while (received < declared &&
                       (n = recv(client, content + received, declared - received, 0)) > 0)
                    received += (size_t)n;
                if (received != declared) code = 400;
                else {
                    FILE *f = fopen(state_path, "wb");
                    if (!f || fwrite(content, 1, declared, f) != declared) code = 500;
                    if (f) fclose(f);
                }
            }
        }
        if (code == 200 && state && authorized) {
            FILE *f = fopen(state_path, "rb");
            if (f) {
                length = fread(content, 1, sizeof(content), f);
                fclose(f);
            }
        } else if (code == 200) {
            const char *page = strstr(request, " /profile ") ? "application profile\n" : "healthy\n";
            length = strlen(page);
            memcpy(content, page, length);
        }
        char response[512];
        int h = snprintf(response, sizeof(response),
            "HTTP/1.0 %d %s\r\nServer: legitimate-service\r\n"
            "Content-Length: %zu\r\nAllow: GET, HEAD, PUT, OPTIONS\r\n"
            "Access-Control-Allow-Origin: https://example.test\r\nConnection: close\r\n\r\n",
            code, code == 200 ? "OK" : code == 204 ? "No Content" : code == 401 ? "Unauthorized" : "Error", length);
        if (h > 0) {
            send(client, response, (size_t)h, MSG_NOSIGNAL);
            if (code == 200 && !head) send(client, content, length, MSG_NOSIGNAL);
        }
        close(client);
    }
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "ports") == 0) {
        int sockets[4];
        for (int i = 0; i < 4; i++) sockets[i] = bound_socket(0);
        for (int i = 0; i < 4; i++) {
            printf("%d%s", local_port(sockets[i]), i == 3 ? "\n" : " ");
            close(sockets[i]);
        }
        return 0;
    }
    if (argc != 4) {
        fprintf(stderr, "Usage: http-fixture ports | PORT TOKEN STATE_FILE\n");
        return 2;
    }
    signal(SIGPIPE, SIG_IGN);
    serve(bound_socket(atoi(argv[1])), argv[2], argv[3]);
}
