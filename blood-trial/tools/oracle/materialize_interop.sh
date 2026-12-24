#!/bin/sh
# Rails and Blood on one set of real tables: each syncs its own copy of 36 ledgers that Rails made,
# the results are compared, and then each syncs the other's copy, rows and all.
#
#   blood-trial/tools/oracle/materialize_interop.sh      (after `bin/dx oracle ...` has loaded the schema)
#
# It works in a database of its own, `store_interop`, on this checkout's server, and drops it.
set -eu
cd "$(dirname "$0")/../../.."
eval "$(bin/dx env)"
bin=$(mktemp -d)
# Docker's build log shares stdout with the program, so the lines meant for this script are marked.
rails() {
  db=$1; shift
  bin/dx rails env RAILS_ENV=test POSTGRES_DB="$db" bin/rails runner "$@" >"$bin/out" 2>"$bin/log" || { tail -30 "$bin/log" >&2; exit 1; }
  sed -n 's/^interop: //p' "$bin/out"
}
script=blood-trial/tools/oracle/materialize_interop.rb
trap 'rails postgres "ActiveRecord::Base.connection.execute(%q(DROP DATABASE IF EXISTS store_interop))"; rm -rf "$bin"' EXIT

sync_with_blood() {
  (cd blood-trial && DATABASE_URL="${DATABASE_URL%/*}/store_interop" STORE_INTEROP="$1" BLOOD_NO_VERDICT_CACHE=1 blood test store -k "interop:" >"$bin/log" 2>&1) \
    || { cat "$bin/log" >&2; exit 1; }
}

rails postgres 'c = ActiveRecord::Base.connection; c.execute("DROP DATABASE IF EXISTS store_interop"); c.execute("CREATE DATABASE store_interop TEMPLATE maybe_test")'
ids=$(rails store_interop "$script" prepare)
sync_with_blood "$ids"
ids=$(rails store_interop "$script" compare)
sync_with_blood "$ids"
rails store_interop "$script" finish
