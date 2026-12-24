#!/usr/bin/env bash
# The negative control of check-ci (make ci-check-negative-control). The clean
# tree must pass first; then each rule's fault is planted in a scratch copy of
# the workflows (one fault per copy, under build/), and check-ci must go red
# on that copy by that rule's name. Reads and writes files under build/ only.
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$repo"
check=tools/checkci/check-ci.sh
nc=build/ci-check-nc

if ! bash "$check" . > /dev/null; then
  bash "$check" . || true
  echo "NEGATIVE CONTROL FAILED: ci-check is red on the clean tree, so no red below would be the planted fault"
  exit 1
fi

rm -rf "$nc"
mkdir -p "$nc"

# copy <name>: a fresh root holding the tree's workflows, actions and pins
copy() {
  local dst="$nc/$1"
  mkdir -p "$dst/make"
  cp -R .github "$dst/.github"
  cp make/python-toolchain.mk "$dst/make/"
  echo "$dst"
}

# expect <name> <rule> <what>: check-ci on the copy is red, by the rule's name
expect() {
  local dst="$nc/$1" rule=$2 what=$3
  if bash "$check" "$dst" > "$dst.log" 2>&1; then
    cat "$dst.log"
    echo "NEGATIVE CONTROL FAILED: $what passed ci-check"
    exit 1
  fi
  if ! grep -q "^ci-check FAIL \[$rule\]" "$dst.log"; then
    cat "$dst.log"
    echo "NEGATIVE CONTROL FAILED: $what went red, but not by [$rule]"
    exit 1
  fi
  echo "ci-check-negative-control: $what -> red by [$rule]"
}

wf=.github/workflows/ci.yml

d=$(copy path-interpreter)
printf '      - run: python3 -I tests/run.py\n' >> "$d/$wf"
expect path-interpreter path-interpreter "a step running python3 from PATH in ci.yml"

d=$(copy path-interpreter-action)
printf '    - shell: bash\n      run: python3.11 -m pip install mypy\n' >> "$d/.github/actions/python/action.yml"
expect path-interpreter-action path-interpreter "a step running python3.11 from PATH in the pins action"

d=$(copy setup-python)
printf '      - uses: actions/setup-python@e797f83bcb11b83ae66e0230d6156d7c80228e7c\n' >> "$d/$wf"
expect setup-python path-interpreter "actions/setup-python in ci.yml"

d=$(copy python-version-key)
sed 's/python-version: .*floor }}$/python-version: "3.11"/' .github/actions/python/action.yml > "$d/.github/actions/python/action.yml"
expect python-version-key foreign-pin "a python-version: written out in the pins action"

d=$(copy foreign-version)
printf '      - run: make dist-python PYTHON_FLOOR_VERSION=3.11.9\n' >> "$d/$wf"
expect foreign-version foreign-pin "a CPython version other than the pins in ci.yml"

d=$(copy foreign-sha)
printf '      - run: echo 0000000000000000000000000000000000000000000000000000000000000000\n' >> "$d/$wf"
expect foreign-sha foreign-pin "a sha256 other than the pins in ci.yml"

d=$(copy foreign-mypy)
printf '      - run: echo mypy==1.19.0\n' >> "$d/$wf"
expect foreign-mypy foreign-pin "a mypy version other than the lock in ci.yml"

d=$(copy unpinned-test)
grep -v 'uses: ./.github/actions/python' "$wf" > "$d/$wf"
expect unpinned-test unpinned-test "make test with the pins-restoring step removed from ci.yml"

d=$(copy no-test)
grep -vE 'make( [^ ]+)* test( |$)' "$wf" > "$d/$wf"
expect no-test no-test "ci.yml with every make test removed"

d=$(copy mutable-action)
printf '      - uses: actions/checkout@v4\n' >> "$d/$wf"
expect mutable-action mutable-action "an action named by a tag in ci.yml"

d=$(copy self-hosted)
sed 's/^    runs-on: .*$/    runs-on: [self-hosted, Linux]/' "$wf" > "$d/$wf"
expect self-hosted self-hosted "ci.yml with its jobs on a self-hosted runner"

echo "ci-check-negative-control: every rule's planted fault turns ci-check red by that rule's name"
