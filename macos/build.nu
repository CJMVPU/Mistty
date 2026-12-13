#!/usr/bin/env nu
# Compatibility entry for existing developer commands.
def --wrapped main [...args: string] {
    ^python3 ($env.FILE_PWD | path join "../scripts/build.py") native ...$args
    exit $env.LAST_EXIT_CODE
}
