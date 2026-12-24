#!/bin/sh
# Throwaway test certificates: one trusted root, one stranger, and leaves that are wrong in one way each.
set -eu; cd "$(dirname "$0")"
ca() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout $1.key -out $1.pem -subj "/CN=$1" -days 3650 -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign 2>/dev/null; }
leaf() { # name ca san from to
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout $1.key -out $1.csr -subj "/CN=$1" 2>/dev/null
  printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\nkeyUsage=digitalSignature\n' "$3" > $1.ext
  openssl x509 -req -in $1.csr -CA $2.pem -CAkey $2.key -CAcreateserial -out $1.pem -not_before $4 -not_after $5 -extfile $1.ext 2>/dev/null; rm $1.csr $1.ext; }
ca root; ca stranger
leaf good root DNS:good.test 20260101000000Z 20270601000000Z
leaf expired root DNS:expired.test 20250101000000Z 20251231000000Z
leaf future root DNS:future.test 20290101000000Z 20300101000000Z
leaf wrong root DNS:someone-else.test 20260101000000Z 20270601000000Z
leaf untrusted stranger DNS:untrusted.test 20260101000000Z 20270601000000Z
