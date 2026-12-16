#include <errno.h>
#include <poll.h>
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>

static int sendall(int fd, const void *p, size_t n) {
    const char *s = p;
    while (n) {
        ssize_t k = write(fd, s, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return -1;
        s += k;
        n -= k;
    }
    return 0;
}

static int readall(void *p, size_t n) {
    char *s = p;
    while (n) {
        ssize_t k = read(0, s, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return -1;
        s += k;
        n -= k;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    struct winsize ws = {.ws_col = atoi(argv[1]), .ws_row = atoi(argv[2])};
    int master;
    prctl(PR_SET_PDEATHSIG, SIGHUP);
    pid_t child = forkpty(&master, NULL, NULL, &ws);
    if (child < 0) { perror("forkpty"); return 1; }
    if (child == 0) {
        signal(SIGPIPE, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        execl("/system/bin/sh", "sh", "-i", (char *)NULL);
        perror("sh");
        _exit(127);
    }
    signal(SIGPIPE, SIG_IGN);
    struct pollfd io[] = {{master, POLLIN, 0}, {0, POLLIN, 0}};
    unsigned char buf[16384];
    for (;;) {
        int n = poll(io, 2, -1);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) break;
        if (io[0].revents) {
            ssize_t count = read(master, buf, sizeof(buf));
            if (count <= 0 || sendall(1, buf, count)) break;
        }
        if (io[1].revents) {
            // The private pipe carries framed input and resize events, never terminal escapes as control messages.
            unsigned char h[5];
            if (readall(h, sizeof(h))) break;
            if (h[0] == 1) {
                ws.ws_col = (h[1] << 8) | h[2];
                ws.ws_row = (h[3] << 8) | h[4];
                if (ws.ws_col && ws.ws_row) ioctl(master, TIOCSWINSZ, &ws);
            } else if (h[0] == 0) {
                uint32_t size = (uint32_t)h[1] << 24 | h[2] << 16 | h[3] << 8 | h[4];
                if (size > sizeof(buf) || readall(buf, size) || sendall(master, buf, size)) break;
            } else break;
        }
    }
    pid_t fg = tcgetpgrp(master);
    if (fg > 1 && fg != getpgrp()) kill(-fg, SIGHUP);
    close(master);
    kill(child, SIGHUP);
    int status = 0;
    for (int i=0; i<20; i++) {
        if (waitpid(child, &status, WNOHANG) != 0) return WIFEXITED(status) ? WEXITSTATUS(status) : 0;
        usleep(25000);
    }
    kill(child, SIGKILL);
    waitpid(child, &status, 0);
    return 0;
}
