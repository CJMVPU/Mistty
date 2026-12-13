#include "SessionChild.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int exec_command(const char *const *argv, const char *const *envp, const char *path) {
    const char *file = argv[0];
    if (strchr(file, '/')) {
        execve(file, (char *const *)argv, (char *const *)envp);
        return errno;
    }

    // Match the terminal's launch-time PATH. Relative entries resolve in the
    // child's cwd, and a permission error wins over later missing candidates.
    int last_error = ENOENT;
    int denied = 0;
    size_t file_len = strlen(file);
    for (const char *entry = path; *entry;) {
        size_t len = strcspn(entry, ":");
        if (len > 0) {
            char candidate[PATH_MAX];
            if (len + file_len + 2 > sizeof(candidate)) return ENAMETOOLONG;
            memcpy(candidate, entry, len);
            candidate[len] = '/';
            memcpy(candidate + len + 1, file, file_len + 1);
            execve(candidate, (char *const *)argv, (char *const *)envp);
            last_error = errno;
            if (last_error == EACCES) denied = 1;
            else if (last_error != ENOENT && last_error != ENOTDIR) return last_error;
        }
        entry += len;
        if (*entry == ':') ++entry;
    }
    return denied ? EACCES : last_error;
}

static void write_message(const char *message) {
    size_t left = strlen(message);
    while (left > 0) {
        ssize_t count = write(STDERR_FILENO, message, left);
        if (count == -1 && errno == EINTR) continue;
        if (count <= 0) break;
        message += count;
        left -= (size_t)count;
    }
}

pid_t cghostty_fork_terminal(int control, int child, const char *const *argv,
                             const char *const *envp, const char *cwd,
                             const char *search_path, const struct rlimit *nofile) {
    pid_t pid = fork();
    if (pid != 0) return pid;

    for (int target = STDIN_FILENO; target <= STDERR_FILENO; ++target) {
        int result;
        do {
            result = child == target ? fcntl(target, F_SETFD, 0) : dup2(child, target);
        } while (result == -1 && errno == EINTR);
        if (result == -1) _exit(1);
    }
    if (cwd) (void)chdir(cwd);
    if (nofile) (void)setrlimit(RLIMIT_NOFILE, nofile);

    static const int reset[] = {SIGABRT, SIGALRM, SIGBUS, SIGCHLD, SIGFPE, SIGHUP,
                                SIGILL, SIGINT, SIGPIPE, SIGSEGV, SIGTRAP, SIGTERM, SIGQUIT};
    struct sigaction action = {.sa_handler = SIG_DFL};
    sigemptyset(&action.sa_mask);
    for (size_t i = 0; i < sizeof(reset) / sizeof(reset[0]); ++i)
        (void)sigaction(reset[i], &action, NULL);

    if (setsid() == -1 || ioctl(STDIN_FILENO, TIOCSCTTY, 0) == -1)
        write_message("error initializing child's controlling terminal\n");
    if (child > STDERR_FILENO) close(child);
    if (control > STDERR_FILENO) close(control);

    int error = exec_command(argv, envp, search_path);
    if (error == ENOENT) {
        write_message("Requested executable not found. Please verify the command is on\nthe PATH and try again.\n");
    } else {
        // Keep the kernel's symbolic error without calling strerror or
        // formatted I/O in the fork child.
        const char *name;
#define ERROR_NAME(value) case value: name = #value; break
        switch (error) {
            ERROR_NAME(E2BIG); ERROR_NAME(EACCES); ERROR_NAME(EAGAIN); ERROR_NAME(EBADARCH);
            ERROR_NAME(EBADEXEC); ERROR_NAME(EBADMACHO); ERROR_NAME(EFAULT); ERROR_NAME(EINTR);
            ERROR_NAME(EINVAL); ERROR_NAME(EIO); ERROR_NAME(ELOOP); ERROR_NAME(ENAMETOOLONG);
            ERROR_NAME(ENOEXEC); ERROR_NAME(ENOMEM); ERROR_NAME(ENOTDIR); ERROR_NAME(EPERM);
            ERROR_NAME(ESHLIBVERS); ERROR_NAME(ETXTBSY);
            default: name = NULL; break;
        }
#undef ERROR_NAME
        char number[16];
        if (!name) {
            char *digit = number + sizeof(number);
            *--digit = '\0';
            do {
                *--digit = (char)('0' + error % 10);
                error /= 10;
            } while (error);
            name = digit;
        }
        write_message("exec syscall failed with unexpected error: ");
        write_message(name);
        write_message("\n");
    }
    _exit(1);
}
