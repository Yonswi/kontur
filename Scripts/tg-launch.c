#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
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
            char byte;
            ssize_t count;
            do {
                count = read(STDIN_FILENO, &byte, 1);
            } while (count > 0 || (count < 0 && errno == EINTR));
            if (getppid() == engine) {
                kill(engine, SIGTERM);
                struct timespec grace = { .tv_sec = 2 };
                while (nanosleep(&grace, &grace) < 0 && errno == EINTR) {}
                if (getppid() == engine) kill(engine, SIGKILL);
            }
            _exit(0);
        }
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

    char *args[argc + 5];
    args[0] = python;
    args[1] = "-I";
    args[2] = "-S";
    args[3] = "-B";
    args[4] = script;
    for (int i = 1; i < argc; ++i) args[i + 4] = argv[i];
    args[argc + 4] = NULL;
    execv(python, args);
    perror("Bundled Python");
    return 70;
}
