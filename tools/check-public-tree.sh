#!/bin/bash
# Scan the public tree for personal data and for files that must never be published.
# Usage: check-public-tree.sh [REPO_DIR [STRINGS_FILE...]]
#   REPO_DIR      default: the repository root (the folder above tools/)
#   STRINGS_FILE  optional: a file of your own personal strings, one literal string per line ('#' = comment),
#                 searched case-insensitively: your names, e-mail addresses, domains, host names, device addresses,
#                 old passwords, ... Keep it outside the repository. Default: ../tools/public-check-strings.txt
#                 relative to REPO_DIR, if that file exists.
# The generic checks (home paths, MAC/BT/IMEI/ICCID patterns, tailnet addresses, e-mail addresses, password
# assignments, firmware/driver and other binary files) always run.
# Exit 0 = no FAIL (WARN lines are known, documented exceptions that need a decision before the export);
# exit 1 = at least one FAIL.
set -uo pipefail
P=$(cd "${1:-$(dirname "$0")/..}" && pwd)
shift || true
STRINGS=("$@")
[ ${#STRINGS[@]} = 0 ] && [ -f "$P/../tools/public-check-strings.txt" ] && STRINGS=("$P/../tools/public-check-strings.txt")
OUT=$(mktemp); trap 'rm -f "$OUT"' EXIT
# (the checks run in pipelines, i.e. subshells: results are counted from $OUT at the end)
fail() { echo "FAIL  $*" | tee -a "$OUT"; }
warn() { echo "WARN  $*" | tee -a "$OUT"; }
cd "$P" || exit 2

# ---- allowlist: hits printed as WARN, not FAIL. Format: path-regex<TAB>line-regex<TAB>reason
# The author and sign-off lines of patches name their contributors, which is legitimate (and required for kernel
# patches). A personal string found there is the identity the patch is published under: check that it is the one
# you mean to publish.
ALLOW=$(cat <<'EOT'
\.patch$	^(From|Signed-off-by|Co-developed-by):	patch authorship line (a contributor's identity)
EOT
)
allowed() {	# allowed FILE LINE -> prints the reason and returns 0 when allowlisted
	local f=$1 l=$2 pr lr why
	while IFS=$'\t' read -r pr lr why; do
		[ -n "$pr" ] || continue
		if [[ $f =~ $pr ]] && [[ $l =~ $lr ]]; then echo "$why"; return 0; fi
	done <<< "$ALLOW"
	return 1
}
report() {	# report LABEL < "file:line:text" lines
	local label=$1 f n t why
	while IFS= read -r hit; do
		f=${hit%%:*}; t=${hit#*:}; n=${t%%:*}; t=${t#*:}
		if why=$(allowed "$f" "$t"); then warn "$label  $f:$n  ($why)"
		else fail "$label  $f:$n: ${t:0:160}"; fi
	done
}
# grep over every text file in the tree (this script itself excluded: it names the patterns)
G() { grep -rnI --exclude-dir=.git --exclude=check-public-tree.sh "$@" . | sed 's|^\./||'; }

echo "== personal names, paths, hosts"
G -E '/home/'                             | report "path /home/"
G -E '/work/private|-private/'            | report "private path"
G -E '\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}\b' | report "tailnet (CGNAT) IPv4 address"
G -iE 'fd7a:115c:a1e0:[0-9a-f]'           | report "tailnet IPv6 address"
G -iE '\.ts\.net\b'                       | report "tailnet host name"

echo "== hardware identities"
G -iE '\b([0-9a-f]{2}:){5}[0-9a-f]{2}\b'  | report "MAC/BT address"
G -iE '\b([0-9a-f]{2}-){5}[0-9a-f]{2}\b'  | report "MAC address (Windows form)"
# (the all-zero placeholder is not an address)
G -iE 'bd-address = \[ *([0-9a-f]{2} +){5}[0-9a-f]{2} *\]' | grep -viE 'bd-address = \[ *(00 +){5}00 *\]' |
	report "BT address byte array (DT)"
G -E '\b[0-9]{15}\b'                       | report "15-digit number (IMEI?)"
G -E '\b89[0-9]{17,18}\b'                  | report "ICCID (SIM) number"
G -iE '\b(imei|iccid|imsi|msisdn)\b[^a-z]*[0-9]{6,}' | report "modem/SIM identity"

echo "== e-mail addresses"
# In patches: From:/Signed-off-by:/Co-developed-by: lines are WARN (one line per patch, see the allowlist); the
# other trailers (Reviewed-by:, Tested-by:, Cc:, Link:, ...) and the diff lines themselves (copyright headers,
# MODULE_AUTHOR) carry other people's published addresses and are skipped. Anything else is a FAIL.
G -iE '[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}' |
	while IFS= read -r hit; do
		f=${hit%%:*}; l=${hit#*:*:}
		case "$f" in *.patch)
			[[ $l =~ ^(From|Signed-off-by|Co-developed-by): ]] && { echo "$f"; continue; }
			[[ $l =~ ^([A-Z][a-z]+(-[a-z]+)*-by|Cc|Link):\  || $l =~ ^[-+\ ] ]] && continue ;;
		esac
		# not addresses: systemd template units (getty@tty1.service), localhost / example domains
		t=$(echo "$l" | grep -oiE '[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}' |
			grep -viE '\.(service|socket|timer|target|mount|path)$|@(localhost|example\.(com|org|net))$')
		[ -n "$t" ] && echo "$hit"
	done | awk -F: 'NF == 1 { n[$1]++; next } { print } END { for (f in n) print f ":0:" n[f] }' | sort |
	while IFS= read -r hit; do
		f=${hit%%:*}; t=${hit#*:}; n=${t%%:*}; t=${t#*:}
		if [ "$n" = 0 ]; then warn "e-mail address  $f  ($t patch authorship line(s): contributor identities, legitimate in a patch)"
		else echo "$hit" | report "e-mail address"; fi
	done

echo "== passwords"
# an assignment (password=..., passwd: "...") rather than prose; real old passwords go in your STRINGS_FILE
G -iE '(password|passwd|passphrase)[[:space:]]*(=|:[[:space:]]*["'"'"'`])[[:space:]]*[^[:space:]$]{4,}' | report "password assignment"

echo "== personal strings (STRINGS_FILE)"
if [ ${#STRINGS[@]} = 0 ]; then
	warn "no STRINGS_FILE: names, domains, device addresses and old passwords were NOT checked"
fi
for sf in "${STRINGS[@]}"; do
	[ -r "$sf" ] || { echo "cannot read $sf"; exit 2; }
	n=0
	while IFS= read -r s; do
		case "$s" in ''|'#'*) continue ;; esac
		n=$((n + 1))
		G -iF -- "$s" | report "personal string #$n of $(basename "$sf")"
	done < "$sf"
	echo "  $n string(s) from $sf checked"
done

echo "== firmware and Windows driver files"
find . -path ./.git -prune -o -type f -print | sed 's|^\./||' |
	grep -iE '\.(elf|mbn|mdt|b[0-9]{2}|bin|jsn|inf|sys|cat|dll|exe|efi|tlv|tplg|msi|cab|zst)$' |
	while IFS= read -r f; do fail "firmware/driver-type file  $f"; done
# any other binary file (keyrings are the only expected ones)
find . -path ./.git -prune -o -type f -print | sed 's|^\./||' | while IFS= read -r f; do
	case "$f" in *.gpg) continue ;; esac
	grep -qI . "$f" 2>/dev/null || [ ! -s "$f" ] || fail "binary file  $f"
done

fails=$(grep -c '^FAIL' "$OUT"); warns=$(grep -c '^WARN' "$OUT")
echo "== summary: $fails FAIL, $warns WARN"
[ "$fails" = 0 ]
