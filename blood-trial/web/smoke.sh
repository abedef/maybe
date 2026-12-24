#!/bin/sh
# Builds the page and tries it in a real browser (tools/smoke.js). Run by `bin/dx web-test` and at the end
# of `ci.sh`. A machine that cannot build the page or has no browser skips it, saying why, and passes:
# only a check that ran and failed, or a build that broke, fails. WEB_SMOKE=require turns a skip into a
# failure, for a machine that is known to have everything.
set -u
cd "$(dirname "$0")/.."
skip() {
  echo "web smoke test: SKIPPED: $1"
  [ "${WEB_SMOKE:-}" = require ] && exit 1
  exit 0
}
command -v node >/dev/null || skip "no node on this machine"
node -e "require('playwright')" 2>/dev/null || skip "Playwright is not installed for node (npm install -g playwright, then npx playwright install chromium)"
site=$(mktemp -d)
trap 'rm -rf "$site"' EXIT
web/build.sh "$site"
case $? in
  0) ;;
  3) skip "the page cannot be built here (see the line above)" ;;
  *) echo "web smoke test: the page did not build" >&2; exit 1 ;;
esac
node web/tools/smoke.js "$site" "$@"
case $? in
  0) ;;
  3) skip "no browser could be started (see the line above)" ;;
  *) exit 1 ;;
esac
