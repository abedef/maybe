#!/bin/sh
# The one definition of "the Blood workspace passes". Run by `bin/dx test`, by
# `bin/dx linux` inside a Linux container, and by .github/workflows/blood.yml.
# Extra arguments go to `blood test` (for example: ./ci.sh -k money).
set -eu
cd "$(dirname "$0")"

blood --version
blood pkg fetch
blood check

# Lint only our own packages: a bare `blood lint` also lints fetched dependencies, and some of
# Blood's own packages (verify, tls) do not pass it. Add new workspace members here.
# `blood lint` exits 0 even when it reports findings, so read its verdict line.
lint_out=$(blood lint money money.laws balance store holding transfer series csvimport anchor income sheet rules budget market search serverproof 2>&1) || { printf '%s\n' "$lint_out"; exit 1; }
printf '%s\n' "$lint_out"
printf '%s\n' "$lint_out" | grep -q '^ok: 0 lint findings' || { echo "ci: lint findings must be fixed" >&2; exit 1; }

BLOOD_NO_VERDICT_CACHE=1 blood test "$@"
