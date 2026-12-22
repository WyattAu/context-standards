#!/usr/bin/env bash
# Seeded-violation tests for scripts/context-audit.py: a gate that cannot fail
# is not a gate. Every path is redirected into a temp fixture, so no estate
# checkout is touched.
# Usage: bash scripts/tests/test-context-audit.sh
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd)
CA="$REPO/scripts/context-audit.py"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0 FAILS=0
D=""

ok()  { PASS=$((PASS + 1)); }
bad() { FAILS=$((FAILS + 1)); echo "FAIL: $*"; }

new_case() { D="$TMP/$1"; mkdir -p "$D"; }

# Every run gets the same redirected roots; only --repos differs per case.
base() {
  mkdir -p "$D/repos" "$D/skills" "$D/dist/scripts" "$D/canon/scripts"
  printf 'repos: {}\n' > "$D/estate.yml"
}
args() { printf '%s\0' --repos-root "$D/repos" --skills-root "$D/skills" \
  --dist "$D/dist" --registry "$D/estate.yml" --canon "$D/canon" "$@"; }

# run_case name want_rc pattern -- extra argv...
run_case() {
  local name=$1 want=${2:-} pat=${3:-}; shift 3
  [ "${1:-}" = "--" ] && shift
  local -a argv; mapfile -d '' argv < <(args "$@")
  local out rc
  out=$(python3 "$CA" "${argv[@]}" 2>&1); rc=$?
  if [ -n "$want" ] && [ "$rc" -ne "$want" ]; then
    bad "$name: exit $rc, want $want. Output: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
    return
  fi
  if [ -n "$pat" ] && ! printf '%s' "$out" | grep -qF "$pat"; then
    bad "$name: missing '$pat'. Output: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
    return
  fi
  ok
}

# 1 clean repo passes
new_case clean; base; mkdir -p "$D/repos/fixture-clean"
printf '# Rules\n\nShort.\n' > "$D/repos/fixture-clean/AGENTS.md"
run_case clean 0 "context-audit: PASS (0 violation(s), 0 warning(s)" -- --repos fixture-clean

# 2 a repo that is not checked out is a warning, a failure under --strict
run_case ghost 0 "repo not checked out locally" -- --repos ghost
run_case ghost-strict 1 "context-audit: FAIL" -- --strict --repos ghost

# 3 L0 word budget overrun
new_case budget; base; mkdir -p "$D/repos/fixture-budget"
{ printf '# Big\n\n'; printf 'word %.0s' {1..160}; printf '\n'; } > "$D/repos/fixture-budget/AGENTS.md"
run_case budget 0 "L0 budget" -- --repos fixture-budget
run_case budget-strict 1 "context-audit: FAIL" -- --strict --repos fixture-budget

# 4 CX-8 never-feed: private key block
new_case key; base; mkdir -p "$D/repos/fixture-key"
printf '# Leak\n\n-----BEGIN OPENSSH PRIVATE KEY-----\n' > "$D/repos/fixture-key/leak.md"
run_case key 1 "CX-8 never-feed" -- --repos fixture-key

# 5 CX-8 never-feed: AWS access key shape
new_case aws; base; mkdir -p "$D/repos/fixture-aws"
printf 'key AKIAABCDEFGHIJKLMNOP here\n' > "$D/repos/fixture-aws/leak.md"
run_case aws 1 "CX-8 never-feed" -- --repos fixture-aws

# 6 registry declares llms_txt but the file is missing, then present
new_case llms; base
printf 'repos:\n  fixture-llms:\n    docs:\n      llms_txt: true\n' > "$D/estate.yml"
mkdir -p "$D/repos/fixture-llms"
run_case llms-missing 1 "registry declares llms_txt: true but llms.txt is missing" -- --repos fixture-llms
printf '# L\n' > "$D/repos/fixture-llms/llms.txt"
run_case llms-present 0 "context-audit: PASS" -- --repos fixture-llms

# 7 CX-13 provenance: PROVENANCE.yml without a rev pin
new_case prov; base; mkdir -p "$D/repos/fixture-prov"
printf 'canon: x\n' > "$D/repos/fixture-prov/PROVENANCE.yml"
run_case prov 1 "PROVENANCE.yml missing rev pin" -- --repos fixture-prov

# 8 M2 adoption tracker: missing file is a warning. The audit also probes the
# hardcoded spec-standards tracker, so the canon checker must exist and pass.
new_case adopt; base; mkdir -p "$D/repos/fixture-adopt"
printf '#!/usr/bin/env python3\nraise SystemExit(0)\n' > "$D/canon/scripts/adoption-check.py"
run_case adopt 0 "M2 adoption" -- --adoption --repos fixture-adopt

# 9 skill budgets are delegated to skill_audit.py, and its lines are ours
new_case skills; base; mkdir -p "$D/repos/fixture-clean"
printf '# Rules\n\nShort.\n' > "$D/repos/fixture-clean/AGENTS.md"
printf '#!/usr/bin/env python3\nprint("V skill-x: description too long")\n' > "$D/dist/scripts/skill_audit.py"
run_case skills 1 "skill budgets" -- --repos fixture-clean

# 10 adoption-check findings from the canon are violations
new_case adoptcheck; base; mkdir -p "$D/repos/fixture-adopt2"
printf '# tracker\n' > "$D/repos/fixture-adopt2/PATTERN_ADOPTION.md"
printf '#!/usr/bin/env python3\nimport sys\nprint("adoption drift")\nsys.exit(1)\n' > "$D/canon/scripts/adoption-check.py"
run_case adoptcheck 1 "adoption drift" -- --adoption --repos fixture-adopt2

echo "test-context-audit: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
