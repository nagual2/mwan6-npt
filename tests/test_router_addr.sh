#!/bin/sh
# Unit tests for mwan6_npt_iface_router_addr() GUA preference (mock `ip`).
# Regression: on dual-address uplinks (GUA + ULA) the old `head -1` picked
# the ULA, and the fallback SNAT rewrote router-originated packets to a
# source the upstream never routes back (prod 2026-11-28: policy-rerouted
# local IPv6 was SNAT'ed to the tb65 ULA and silently dropped).
# Uses RFC 3849 (2001:db8::/32) and RFC 4193 (fc00::/7) addresses only.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG_DIR="$(dirname "$SCRIPT_DIR")"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

MOCK_BIN="$TEST_ROOT/bin"
ADDR_DIR="$TEST_ROOT/addr"
mkdir -p "$MOCK_BIN" "$ADDR_DIR"

cat >"$MOCK_BIN/ip" <<'MOCK'
#!/bin/sh
# mock ip(8): understands `ip -6 addr show dev <dev> scope global` only;
# addresses are read from $MOCK_ADDR_DIR/<dev> (one per line).
if [ "$1" = "-6" ] && [ "$2" = "addr" ] && [ "$3" = "show" ] \
    && [ "$4" = "dev" ] && [ "$6" = "scope" ] && [ "$7" = "global" ]; then
    file="$MOCK_ADDR_DIR/$5"
    [ -f "$file" ] || exit 0
    while IFS= read -r addr; do
        [ -n "$addr" ] || continue
        printf '    inet6 %s/128 scope global \n' "$addr"
    done <"$file"
fi
exit 0
MOCK
chmod +x "$MOCK_BIN/ip"

PATH="$MOCK_BIN:$PATH"
export PATH
export MOCK_ADDR_DIR="$ADDR_DIR"

. "$PKG_DIR/files/usr/share/mwan6-npt/functions.sh"

pass=0
fail=0
log_pass() { echo "[PASS] $1"; pass=$((pass + 1)); }
log_fail() { echo "[FAIL] $1"; fail=$((fail + 1)); }

check() {
    name="$1"
    dev="$2"
    want="$3"
    got="$(mwan6_npt_iface_router_addr "$dev")"
    if [ "$got" = "$want" ]; then
        log_pass "$name"
    else
        log_fail "$name: expected '$want', got '$got'"
    fi
}

# ULA first, GUA second — the prod regression order (`head -1` picked ULA)
printf 'fd00:1111:2222:3333::1\n2001:db8::1\n' >"$ADDR_DIR/ula_first"
check "GUA preferred over ULA" ula_first "2001:db8::1"

# GUA first, ULA second — GUA still wins
printf '2001:db8::1\nfd00:1111:2222:3333::1\n' >"$ADDR_DIR/gua_first"
check "GUA kept when first" gua_first "2001:db8::1"

# ULA-only uplink — ULA stays the SNAT target, no regression
printf 'fd00:db8:67::2\n' >"$ADDR_DIR/ula_only"
check "ULA fallback when no GUA" ula_only "fd00:db8:67::2"

# Multiple GUAs — first GUA wins
printf '2001:db8::1\n2001:db8::2\nfd00:1111:2222:3333::1\n' >"$ADDR_DIR/two_gua"
check "first GUA among many" two_gua "2001:db8::1"

# No global addresses — empty result (caller skips the fallback rule)
printf '' >"$ADDR_DIR/none"
check "empty when no addresses" none ""

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
