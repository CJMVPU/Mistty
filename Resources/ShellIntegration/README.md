# Mistty shell integration

See the [user guide](../../README.md) for installation and upgrade instructions.

## Implementation Details

### Bash

Automatic [Bash](https://www.gnu.org/software/bash/) shell integration works by
starting Bash in POSIX mode and using the `ENV` environment variable to load
our integration script (`bash/mistty.bash`). This prevents Bash from loading
its normal startup files, which becomes our script's responsibility (along with
disabling POSIX mode).

Bash shell integration can also be sourced manually from `bash/mistty.bash`.
This also works for older versions of Bash.

```bash
# Mistty shell integration for Bash. This must be at the top of your bashrc!
if [ -n "${MISTTY_RESOURCES_DIR}" ]; then
    builtin source "${MISTTY_RESOURCES_DIR}/shell-integration/bash/mistty.bash"
fi
```

> [!NOTE]
>
> The version of Bash distributed with macOS (`/bin/bash`) does not support
> automatic shell integration. You'll need to manually source the shell
> integration script (as shown above). You can also install a standard
> version of Bash from Homebrew or elsewhere and set it as your shell.

### Elvish

For [Elvish](https://elv.sh), `$MISTTY_RESOURCES_DIR/shell-integration`
contains an `./elvish/lib/mistty-integration.elv` file.

Elvish, on startup, searches for paths defined in `XDG_DATA_DIRS`
variable for `./elvish/lib/*.elv` files and imports them. They are thus
made available for use as modules by way of `use <filename>`.

Mistty launches Elvish, passing the environment with `XDG_DATA_DIRS` prepended
with `$MISTTY_RESOURCES_DIR/shell-integration`. It contains
`./elvish/lib/mistty-integration.elv`. The user can then import it
by `use mistty-integration` every time after shell startup or
autostart integration in `$XDG_CONFIG_HOME/elvish/rc.elv`,
which will run the integration routines.

If you decide to autostart `mistty-integration` with `rc.elv`, you should
detect whether the terminal is Mistty or not. To do this, add this to the end
of your `rc.elv` file:

```elvish
if (eq $E:TERM "xterm-mistty") {
  try { use mistty-integration } catch { }
}
```

### Fish

For [Fish](https://fishshell.com/), Mistty prepends to the
`XDG_DATA_DIRS` directory. Fish automatically loads configuration
files in `<XDG_DATA_DIR>/fish/vendor_conf.d/*.fish` on startup,
allowing us to automatically integrate with the shell. For details
on the Fish startup process, see the
[Fish documentation](https://fishshell.com/docs/current/language.html).

### Nushell

For [Nushell](https://www.nushell.sh/), Mistty prepends to the
`XDG_DATA_DIRS` directory, making the `mistty` module available through
Nushell's vendor autoload mechanism. Mistty then automatically imports
the module using the `-e "use mistty *"` flag when starting Nushell.

Nushell provides many shell features itself, such as `title` and `cursor`,
so our integration focuses on Mistty-specific features like `sudo`,
`ssh-env`, and `ssh-terminfo`.

The shell integration is automatically enabled when running Nushell in Mistty,
but you can also load it manually is shell integration is disabled:

```nushell
source $MISTTY_RESOURCES_DIR/shell-integration/nushell/vendor/autoload/mistty.nu
use mistty *
```

### Zsh

Automatic [Zsh](https://www.zsh.org/) integration works by temporarily setting
`ZDOTDIR` to our `zsh` directory. An existing `ZDOTDIR` environment variable
value will be retained and restored after our shell integration scripts are
run.

However, if `ZDOTDIR` is set in a system-wide file like `/etc/zshenv`, it will
override Mistty's `ZDOTDIR` value, preventing the shell integration from being
loaded. In this case, the shell integration needs to be loaded manually.

To load the Zsh shell integration manually:

```zsh
if [[ -n $MISTTY_RESOURCES_DIR ]]; then
  source "$MISTTY_RESOURCES_DIR"/shell-integration/zsh/mistty-integration
fi
```

Shell integration requires Zsh 5.1+.
