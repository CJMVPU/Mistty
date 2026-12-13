#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <sys/resource.h>
#include <sys/types.h>

// Only the parent returns. Child setup after fork cannot enter the Swift runtime.
pid_t cghostty_fork_terminal(int control, int child,
                             const char* _Nullable const* _Nonnull argv,
                             const char* _Nullable const* _Nonnull envp,
                             const char* _Nullable cwd,
                             const char* _Nonnull search_path,
                             const struct rlimit* _Nullable nofile);
