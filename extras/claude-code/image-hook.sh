# shellcheck shell=bash
# EXTRAS=claude-code: Anthropic's Claude Code CLI (a pinned release, checked against its sha256) as
# /usr/local/bin/claude for every user. Sourced by scripts/41-customize.sh ($ROOT, $WORK, inr). OFF by default.
# Root-owned, so it cannot update itself; a user who wants self-updates runs `claude install` once, which puts
# a per-user copy in ~/.local/bin (first on PATH in Ubuntu's default ~/.profile).
# NOT TESTED in this form: earlier builds installed it per user at build time; this system-wide variant is new.
CLAUDE_VER=${CLAUDE_VER:-2.1.316}
CLAUDE_SHA=${CLAUDE_SHA:-55cdb8e162d190432696ea54010e0fca2e18d06fa7a7127fd563b9ffd4f22624}
mkdir -p "$WORK/cache/src"
CLAUDE_BIN=$WORK/cache/src/claude-$CLAUDE_VER-linux-arm64
[ -f "$CLAUDE_BIN" ] || curl -fsSL -o "$CLAUDE_BIN" "https://downloads.claude.ai/claude-code-releases/$CLAUDE_VER/linux-arm64/claude"
echo "$CLAUDE_SHA  $CLAUDE_BIN" | sha256sum -c - >/dev/null || { echo "Claude Code binary checksum mismatch"; exit 1; }
install -m 0755 "$CLAUDE_BIN" "$ROOT/usr/local/bin/claude"
