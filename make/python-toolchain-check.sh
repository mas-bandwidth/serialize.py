#!/bin/sh
# make/python-toolchain-check.sh: the pins are what they say
# (make/python-toolchain.mk, python-toolchain-check).
#
# Reads PYTHON, PYTHON_FLOOR, MYPY and the expected versions from the
# environment make sets, and refuses, by pin name, an interpreter whose own
# sys.version_info is not its pinned release and an analyzer whose own
# --version is not the locked mypy. Every interpreter runs isolated (-I).
set -u
fail=0

refuse() {
	echo "python-toolchain-check REFUSES: $*"
	fail=1
}

version_of() {
	"$1" -I -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null
}

check_interpreter() {
	pin=$1 path=$2 want=$3
	got=$(version_of "$path")
	if [ "$got" != "$want" ]; then
		refuse "the pinned $pin is CPython ${got:-<no answer>}, the pin is $want"
		echo "  $pin = $path"
		echo "  make dist-python builds the pinned interpreters into dist/"
	fi
}

check_interpreter PYTHON "${PYTHON:?PYTHON is not set; run this through make python-toolchain-check}" "${PYTHON_CURRENT_VERSION:?}"
check_interpreter PYTHON_FLOOR "${PYTHON_FLOOR:?}" "${PYTHON_FLOOR_VERSION:?}"

mypy_want=${PYTHON_MYPY_VERSION:?}
# MYPY may be a command with arguments, as "python3 -m mypy"
# shellcheck disable=SC2086
mypy_got=$(${MYPY:?} --version 2>/dev/null)
case "$mypy_got" in
"mypy $mypy_want "* | "mypy $mypy_want") ;;
*)
	refuse "the pinned MYPY reports \"${mypy_got:-<no answer>}\", the lock is mypy $mypy_want"
	echo "  MYPY = $MYPY"
	echo "  make dist-python installs it from make/python-mypy.lock"
	;;
esac

if [ $fail -ne 0 ]; then
	exit 1
fi
echo "python-toolchain-check: PYTHON is CPython $PYTHON_CURRENT_VERSION, PYTHON_FLOOR is CPython $PYTHON_FLOOR_VERSION, MYPY is mypy $mypy_want"
