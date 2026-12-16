# shellcheck shell=bash
# Sourced by scripts/60-verify-vm.sh when the image was built with EXTRAS=claude-code ($R, chk from there).
chk "extra claude-code: /usr/local/bin/claude installed" test -x "$R/usr/local/bin/claude"
