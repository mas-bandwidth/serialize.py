#!/usr/bin/env bash
# check-ci: the static gate on the workflows (make ci-check). Reads files in
# the tree only: no network, no clock, no service.
#
# usage: tools/checkci/check-ci.sh [root]
#
# Checks every .github/workflows/*.yml and .github/actions/*/action.yml under
# <root> (default: the repository) against the pins make/python-toolchain.mk
# names, and refuses, each by its rule's name:
#
#   path-interpreter  a line that runs an interpreter found on PATH: a bare
#                     python, python3 or python3.N word, an env shebang, or
#                     actions/setup-python anywhere but in the pins action,
#                     .github/actions/python/action.yml
#   foreign-pin       a CPython version, a sha256, or a mypy version other than
#                     make/python-toolchain.mk's, or a python-version: key
#                     that is not read from it
#   unpinned-test     a job that runs make test (or test-floor, test-current,
#                     mypy, negative-control) before the step that restores the
#                     pins, uses: ./.github/actions/python
#   no-test           ci.yml runs no make test at all
#   mutable-action    a remote action named by a tag or branch, not a 40-hex
#                     commit SHA
#   self-hosted       a self-hosted runner, which this public repository has
#                     none of: the job would queue until it is cancelled
#
# Comment lines are not read. Every refusal is printed as
#   ci-check FAIL [<rule>] <file>:<line>: <what>
set -euo pipefail

root=${1:-.}
mk="$root/make/python-toolchain.mk"

if [ ! -f "$mk" ]; then
  echo "ci-check FAIL [foreign-pin] make/python-toolchain.mk: missing; there is no pin to hold the workflows to"
  exit 1
fi

pin() { sed -n "s/^$1[[:space:]]*:=[[:space:]]*//p" "$mk" | head -n1; }
floor=$(pin PYTHON_FLOOR_VERSION)
current=$(pin PYTHON_CURRENT_VERSION)
mypy=$(pin PYTHON_MYPY_VERSION)
shas=$(sed -n 's/^PYTHON_SHA256_[0-9.]*[[:space:]]*:=[[:space:]]*//p' "$mk" | tr '\n' ' ')
if [ -z "$floor" ] || [ -z "$current" ] || [ -z "$mypy" ] || [ -z "$shas" ]; then
  echo "ci-check FAIL [foreign-pin] make/python-toolchain.mk: does not name PYTHON_FLOOR_VERSION, PYTHON_CURRENT_VERSION, PYTHON_MYPY_VERSION and a PYTHON_SHA256_<version>"
  exit 1
fi

files=()
for f in "$root"/.github/workflows/*.yml "$root"/.github/actions/*/action.yml; do
  [ -f "$f" ] && files+=("$f")
done
if [ ! -f "$root/.github/workflows/ci.yml" ]; then
  echo "ci-check FAIL [no-test] .github/workflows/ci.yml: missing"
  exit 1
fi

fail=0
for f in "${files[@]}"; do
  rel=${f#"$root"/}
  kind=workflow
  case "$rel" in .github/actions/*) kind=action ;; esac
  ci=0
  [ "$rel" = .github/workflows/ci.yml ] && ci=1
  if ! awk -v file="$rel" -v kind="$kind" -v ci="$ci" \
      -v floor="$floor" -v current="$current" -v mypy="$mypy" -v shas="$shas" '
    function refuse(rule, line, what) {
      printf "ci-check FAIL [%s] %s:%d: %s\n", rule, file, line, what
      bad = 1
    }
    function endjob() {
      job = ""
    }
    BEGIN {
      hex64 = ""
      for (i = 0; i < 64; i++) hex64 = hex64 "[0-9a-f]"
      hex40 = ""
      for (i = 0; i < 40; i++) hex40 = hex40 "[0-9a-f]"
      n = split(shas, s, " ")
      for (i = 1; i <= n; i++) pinned[s[i]] = 1
      injobs = 0; job = ""; tested = 0; bad = 0
    }
    /^[[:space:]]*#/ { next }
    {
      raw = $0
      line = $0
      sub(/[[:space:]]+#.*$/, "", line)
    }
    /^[^[:space:]]/ { endjob(); injobs = (raw ~ /^jobs:/) }
    injobs && raw ~ /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
      endjob()
      job = raw; sub(/^  /, "", job); sub(/:.*$/, "", job)
      restored = 0
    }

    # self-hosted
    line ~ /self-hosted/ {
      refuse("self-hosted", NR, "names a self-hosted runner: " line)
    }

    # path-interpreter
    line ~ /(^|[^A-Za-z0-9_.\/$-])python[0-9.]*([^A-Za-z0-9_.\/-]|$)/ ||
    line ~ /\/usr\/bin\/env[[:space:]]+python/ ||
    (line ~ /setup-python/ && file != ".github/actions/python/action.yml") {
      refuse("path-interpreter", NR, "runs an interpreter from PATH, not a pin: " line)
    }

    # foreign-pin
    line ~ /python-version[[:space:]]*:/ && line !~ /python-version: \$\{\{ steps\.pin\.outputs\.(floor|current) \}\}$/ {
      refuse("foreign-pin", NR, "names a python-version, not the pins of make/python-toolchain.mk")
    }
    {
      rest = line
      while (match(rest, /(^|[^0-9A-Za-z.])3\.[0-9]+(\.[0-9]+)?/)) {
        v = substr(rest, RSTART, RLENGTH); sub(/^[^0-9]/, "", v)
        if (v != floor && v != current)
          refuse("foreign-pin", NR, "names CPython " v ", the pins are " floor " and " current)
        rest = substr(rest, RSTART + RLENGTH)
      }
      rest = line
      while (match(rest, hex64)) {
        v = substr(rest, RSTART, RLENGTH)
        if (!(v in pinned))
          refuse("foreign-pin", NR, "names sha256 " v ", not a pin of make/python-toolchain.mk")
        rest = substr(rest, RSTART + RLENGTH)
      }
      rest = line
      while (match(rest, /mypy(==|@|[[:space:]])[0-9]+\.[0-9]+(\.[0-9]+)?/)) {
        v = substr(rest, RSTART, RLENGTH); sub(/^mypy(==|@|[[:space:]])/, "", v)
        if (v != mypy)
          refuse("foreign-pin", NR, "names mypy " v ", the lock is mypy " mypy)
        rest = substr(rest, RSTART + RLENGTH)
      }
    }

    # mutable-action
    line ~ /uses:[[:space:]]*[^.[:space:]][^[:space:]]*@/ {
      ref = line; sub(/^.*@/, "", ref); sub(/[[:space:]].*$/, "", ref)
      if (ref !~ ("^" hex40 "$"))
        refuse("mutable-action", NR, "uses an action at the mutable ref " ref ", not a commit SHA")
    }

    # unpinned-test, no-test
    line ~ /uses:[[:space:]]*\.\/\.github\/actions\/python([[:space:]]|$)/ { restored = 1 }
    line ~ /(^|[^A-Za-z0-9_-])make([[:space:]]+[^[:space:]]+)*[[:space:]]+(test|test-floor|test-current|mypy|negative-control)([[:space:]]|$)/ {
      if (line ~ /make([[:space:]]+[^[:space:]]+)*[[:space:]]+test([[:space:]]|$)/) tested = 1
      if (kind == "workflow" && !restored)
        refuse("unpinned-test", NR, "runs the tests before uses: ./.github/actions/python restores the pins" (job != "" ? " (job " job ")" : ""))
    }
    END {
      endjob()
      if (ci && !tested) refuse("no-test", NR, "ci.yml never runs make test")
      exit bad
    }
  ' "$f"; then
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "ci-check: FAIL"
  exit 1
fi
echo "ci-check: ${#files[@]} workflow files hold the pins of make/python-toolchain.mk (CPython $floor and $current, mypy $mypy)"
