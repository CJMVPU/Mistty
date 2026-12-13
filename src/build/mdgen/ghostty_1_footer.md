# FILES

_\$HOME/Library/Application Support/com.cjmvpu.mistty/Settings/settings.json_

: Application-managed settings. Use Settings (Cmd+,) to edit them; restart after
saving. Debug builds use `com.cjmvpu.mistty.debug` instead of `com.cjmvpu.mistty`.
Existing profiles in `com.cjmvpu.cghostty` (or its debug counterpart) remain
in use until the new directory contains settings or a configuration file.

_\$HOME/Library/Application Support/com.cjmvpu.cghostty/config.ghostty_

: Legacy configuration imported on the first application launch without stored
settings, together with its referenced files. The import leaves the source files
unchanged; subsequent launches use the application-managed settings.


# ENVIRONMENT

**TERM**

: Defaults to `xterm-ghostty`. Can be configured with the `term` configuration option.

**MISTTY_RESOURCES_DIR**

: Directory containing Mistty resources. Also accepts the legacy `CGHOSTTY_RESOURCES_DIR`.

**XDG_STATE_HOME**

: Base directory for the SSH terminfo cache; defaults to `$HOME/.local/state`.
This does not select a configuration directory.


# BUGS

See GitHub issues: <https://github.com/CJMVPU/cghostty/issues>

# AUTHOR

Mitchell Hashimoto <m@mitchellh.com>
Ghostty contributors <https://github.com/ghostty-org/ghostty/graphs/contributors>

# SEE ALSO

**mistty(5)**
