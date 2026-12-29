#!/bin/bash
# Check that patches/series, applied with "git am" on Linux v7.3, gives exactly the recorded tree. That tree is
# the kernel the tablet runs daily, with two intended differences in the DT: the Bluetooth address in patch 0001 is the
# all-zero placeholder instead of one device's address, and three comment lines of the rear focus motor node lost
# their bring-up dates (see patches/README.md). Git work only, no kernel build.
#
# Usage: verify-public-series.sh KERNEL_GIT_DIR [BRANCH]
#   KERNEL_GIT_DIR: any kernel git repo that has the v7.3 base, either the upstream tag "v7.3" (e.g. a clone made with
#                   "git clone --depth 1 --branch v7.3 https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git")
#                   or a commit with the subject "v7.3" made from the release tarball.
#   BRANCH:         optional; compare with this branch's tree instead of the recorded tree hash.
# Works in a temporary worktree and changes nothing else (the base commit it may create is not on any branch).
set -euo pipefail
K=${1:?usage: $0 KERNEL_GIT_DIR [BRANCH]}; BRANCH=${2:-}
R=$(cd "$(dirname "$0")" && pwd)
BASE_TREE=f15369adcdc94462de719fb411f04195ef8a9cac   # v7.3 release tarball tree
WANT=722fabb624433156137dbfd7a7838fd24cd59007        # this series (the daily kernel arcata79 adds one held-back DT patch, see patches/README.md)

if git -C "$K" rev-parse -q --verify 'v7.3^{commit}' >/dev/null; then BASE=$(git -C "$K" rev-parse 'v7.3^{commit}')
else BASE=$(git -C "$K" log --all --format=%H --grep='^v7.3$' -1); fi
[ -n "$BASE" ] || { echo "no v7.3 base (tag v7.3 or a commit named v7.3) in $K"; exit 1; }

W=$(mktemp -d); trap 'git -C "$K" worktree remove --force "$W" 2>/dev/null; rm -rf "$W"' EXIT
git -C "$K" worktree add -q --detach "$W" "$BASE"
export GIT_COMMITTER_NAME=series GIT_COMMITTER_EMAIL=series@localhost GIT_AUTHOR_NAME=series GIT_AUTHOR_EMAIL=series@localhost
if [ "$(git -C "$W" rev-parse HEAD^{tree})" != $BASE_TREE ]; then
	# git tag v7.3 has Documentation/.renames.txt, the release tarball (and so the arcata trees) does not
	git -C "$W" rm -q Documentation/.renames.txt
	git -C "$W" commit -q -m v7.3
fi
b=$(git -C "$W" rev-parse HEAD^{tree})
[ "$b" = $BASE_TREE ] || { echo "base tree $b is not the v7.3 tarball tree $BASE_TREE"; exit 1; }

grep -v '^#' "$R/patches/series" | grep . | sed "s|^|$R/patches/|" | (cd "$W" && xargs git am -q --keep-cr)
n=$(git -C "$W" rev-list --count HEAD~"$(grep -v '^#' "$R/patches/series" | grep -c .)"..HEAD)
a=$(git -C "$W" rev-parse HEAD^{tree})
[ -n "$BRANCH" ] && { WANT=$(git -C "$K" rev-parse "$BRANCH^{tree}"); echo "comparing with $BRANCH"; }
echo "patches applied: $n"; echo "series:   $a"; echo "expected: $WANT"
[ "$a" = "$WANT" ] && echo "IDENTICAL" || { echo "DIFFERENT"; exit 1; }
