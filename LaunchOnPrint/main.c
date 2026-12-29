// Per-user launchd agent. The event descriptors never read CUPS log contents.
#include <cups/cups.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static int run(char *const argv[]) {
    pid_t pid;
    if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) return -1;
    int status;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

// Match the local service rather than a display name chosen in Printers & Scanners.
static bool has_print_job(const char *address) {
    cups_job_t *jobs = NULL;
    int count = cupsGetJobs(&jobs, NULL, 1, CUPS_WHICHJOBS_ACTIVE);
    bool found = false;
    for (int i = 0; i < count && !found; i++) {
        cups_dest_t *dest = cupsGetNamedDest(CUPS_HTTP_DEFAULT, jobs[i].dest, NULL);
        if (!dest) continue;
        const char *uri = cupsGetOption("device-uri", dest->num_options, dest->options);
        found = uri && strcmp(uri, address) == 0;
        cupsFreeDests(1, dest);
    }
    if (count > 0) cupsFreeJobs(count, jobs);
    return found;
}

static void check_queue(char *app, const char *address) {
    if (!has_print_job(address)) return;

    char uid[32];
    snprintf(uid, sizeof(uid), "%u", getuid());
    char *check[] = {"/usr/bin/pgrep", "-q", "-x", "-u", uid, "M04S Print", NULL};
    if (run(check) == 1) {
        char *launch[] = {"/usr/bin/open", "-g", app, NULL};
        run(launch);
    }
}

static int watch(int kq, const char *path) {
    int fd = open(path, O_EVTONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    struct kevent change;
    EV_SET(&change, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR,
           NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE, 0, NULL);
    if (kevent(kq, &change, 1, NULL, 0, NULL) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

int main(int argc, char **argv) {
    if (argc != 3 || argv[1][0] != '/') return EXIT_FAILURE;
    cupsSetServer("/private/var/run/cupsd");
    int kq = kqueue();
    if (kq < 0 || fcntl(kq, F_SETFD, FD_CLOEXEC) < 0) return EXIT_FAILURE;

    // Reattach after log rotation. A queue check after registration also covers
    // jobs submitted before login or during the switch to a new log file.
    for (;;) {
        int dir = watch(kq, "/private/var/log/cups");
        int access_log = watch(kq, "/private/var/log/cups/access_log");
        int error_log = watch(kq, "/private/var/log/cups/error_log");
        bool ready = dir >= 0 && access_log >= 0 && error_log >= 0;
        struct timespec retry = { .tv_sec = 20 };
        check_queue(argv[1], argv[2]);
        for (;;) {
            struct kevent event;
            int n = kevent(kq, NULL, 0, &event, 1, ready ? NULL : &retry);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) return EXIT_FAILURE;
            if (n == 0 || (int)event.ident == dir || (event.flags & EV_ERROR) ||
                (event.fflags & (NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE))) break;

            // Give cupsd time to make the job visible and coalesce submission events.
            usleep(75000);
            check_queue(argv[1], argv[2]);
        }
        if (dir >= 0) close(dir);
        if (access_log >= 0) close(access_log);
        if (error_log >= 0) close(error_log);
    }
}
