% MISTTY(5) Version @@VERSION@@ | Mistty terminal emulator configuration file

# NAME

**mistty** - Mistty terminal emulator configuration file

# DESCRIPTION

Configure Mistty in the Settings window (Cmd+,). The application saves settings
to `$HOME/Library/Application Support/com.cjmvpu.mistty/Settings/settings.json`.
Restart Mistty after saving to apply the changes. Debug builds use
`com.cjmvpu.mistty.debug` instead of `com.cjmvpu.mistty`.
Existing profiles in `com.cjmvpu.cghostty` (or its debug counterpart) remain
in use until the new directory contains settings or a configuration file.

On the first launch without stored settings, the application imports the old
`$HOME/Library/Application Support/com.cjmvpu.cghostty/config.ghostty` file and its
referenced configuration files. The import leaves those files unchanged;
subsequent launches use the stored settings. XDG configuration directories are
not searched.

Explicit command-line configuration files (`--config-file=/absolute/path/file`)
and theme files continue to use the `key = value` syntax below. These examples
describe that text format, not the application's settings JSON:

    # The syntax is "key = value". The whitespace around the equals doesn't matter.
    background = 282c34
    foreground= ffffff

    # Blank lines are ignored!

    keybind = ctrl+z=close_surface
    keybind = ctrl+d=new_split:right

Theme files can set any of the 256 indexed colors in `palette`. The first 16
entries contain eight regular and eight bright colors, illustrated below.
The `palette` key is only accepted in theme files:

    # The first 16 palette entries define the regular and bright ANSI colors.
    #
    # black
    palette = 0=#1d2021
    palette = 8=#7c6f64
    # red
    palette = 1=#cc241d
    palette = 9=#fb4934
    # green
    palette = 2=#98971a
    palette = 10=#b8bb26
    # yellow
    palette = 3=#d79921
    palette = 11=#fabd2f
    # blue
    palette = 4=#458588
    palette = 12=#83a598
    # purple
    palette = 5=#b16286
    palette = 13=#d3869b
    # aqua
    palette = 6=#689d6a
    palette = 14=#8ec07c
    # white
    palette = 7=#a89984
    palette = 15=#fbf1c7

You can view all available configuration options and their documentation by
executing the command `mistty +show-config --default --docs`. Note that this will
output the full default configuration with docs to stdout, so you may want to
pipe that through a pager, an editor, etc.

Note: You'll see a lot of weird blank configurations like `font-family =`. This
is a valid syntax to specify the default behavior (no value). The `+show-config`
outputs it so it's clear that key is defaulting and also to have something to
attach the doc comment to.

You can also see and read all available configuration options in the source
Config structure. The available keys are the keys verbatim, and their possible
values are typically documented in the comments. You also can search for
public Ghostty configuration files for compatible examples and inspiration.

## Configuration Errors

The Settings window validates changes before saving. If stored settings cannot
be loaded, Mistty reports the problem and attempts to recover the previous
valid settings. Errors in explicitly loaded text configuration files are
reported as configuration diagnostics.

## Debugging Configuration

You can verify that configuration is being properly loaded by looking at the
debug output of Mistty.

In the debug output, you should see in the first 20 lines or so messages about
loading (or not loading) a configuration file, as well as any errors it may have
encountered. Configuration errors are also shown in a dedicated window.
Mistty does not treat configuration errors as fatal and
will fall back to default values for erroneous keys.

You can also view the full configuration Mistty is loading using `mistty
+show-config` from the command-line. Use the `--help` flag to see additional options
for that command.

## Logging

Mistty can write logs to `stderr` and the macOS unified log. Unified logging
is enabled by default. Use the system `log` CLI to view release-build logs:

    log stream --level debug --predicate 'subsystem=="com.cjmvpu.cghostty"'

For Debug builds, use the subsystem `com.cjmvpu.cghostty.debug`.
