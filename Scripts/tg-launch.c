#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) return 64;
    // Supervisor owns the write end of this pipe. EOF also covers a GUI crash.
    if (getenv("MENUBAR_SUPERVISED")) {
        pid_t engine = getpid();
        pid_t watcher = fork();
        if (watcher < 0) return 70;
        if (watcher == 0) {
            unsetenv("MENUBAR_TG_SECRET");
            int nullfd = open("/dev/null", O_WRONLY);
            if (nullfd >= 0) {
                dup2(nullfd, STDOUT_FILENO);
                dup2(nullfd, STDERR_FILENO);
                if (nullfd != STDOUT_FILENO && nullfd != STDERR_FILENO) close(nullfd);
            } else {
                close(STDOUT_FILENO);
                close(STDERR_FILENO);
            }
            char byte;
            ssize_t count;
            do {
                count = read(STDIN_FILENO, &byte, 1);
            } while (count > 0 || (count < 0 && errno == EINTR));
            if (getppid() == engine) {
                int kq = kqueue();
                struct kevent ev;
                int watching = 0;
                if (kq >= 0) {
                    EV_SET(&ev, (uintptr_t)engine, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
                    if (kevent(kq, &ev, 1, NULL, 0, NULL) == 0) watching = 1;
                }
                kill(engine, SIGTERM);
                int exited = 0;
                if (watching) {
                    struct timespec grace = { .tv_sec = 2, .tv_nsec = 0 };
                    struct kevent out;
                    int n;
                    do {
                        n = kevent(kq, NULL, 0, &out, 1, &grace);
                    } while (n < 0 && errno == EINTR);
                    if (n > 0) exited = 1;
                    close(kq);
                } else {
                    if (kq >= 0) close(kq);
                    struct timespec grace = { .tv_sec = 2, .tv_nsec = 0 };
                    while (nanosleep(&grace, &grace) < 0 && errno == EINTR) {}
                }
                if (!exited && getppid() == engine) kill(engine, SIGKILL);
            }
            _exit(0);
        }
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull < 0) return 70;
        if (dup2(devnull, STDIN_FILENO) < 0) return 70;
        if (devnull != STDIN_FILENO) close(devnull);
    }
    if (strcmp(argv[1], "--exec") == 0) {
        if (argc < 3) return 64;
        execv(argv[2], argv + 2);
        perror("Engine executable");
        return 70;
    }
    const char *root = argv[1];
    char python[PATH_MAX], script[PATH_MAX];
    if (snprintf(python, sizeof python, "%s/Python/bin/python3.12", root) >= (int)sizeof python ||
        snprintf(script, sizeof script, "%s/Resources/bootstrap.py", root) >= (int)sizeof script) return 64;

    char **args = calloc((size_t)argc + 5, sizeof(char *));
    if (!args) return 71;
    args[0] = python;
    args[1] = "-I";
    args[2] = "-S";
    args[3] = "-B";
    args[4] = script;
    for (int i = 1; i < argc; ++i) args[i + 4] = argv[i];
    args[argc + 4] = NULL;
    execv(python, args);
    perror("Bundled Python");
    free(args);
    return 70;
}
