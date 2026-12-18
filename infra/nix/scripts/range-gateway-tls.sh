#!/usr/bin/env bash
# A private CA for this activation only. Only the gateway needs the leaf key.
set -euo pipefail
umask 077
cd "${1:?expected a private runtime directory}"
days=${2:?expected certificate lifetime in days}
trap 'rm -f gateway-ca-key.pem gateway-leaf.ext gateway.csr' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc -days "$days" \
  -subj '/CN=Ainigma Range Gateway CA' \
  -addext 'basicConstraints=critical,CA:TRUE' \
  -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -keyout "gateway-ca-key.pem" -out "gateway-ca.pem"
printf '%s\n' \
  'basicConstraints=critical,CA:FALSE' \
  'keyUsage=critical,digitalSignature' \
  'extendedKeyUsage=serverAuth' \
  'subjectAltName=DNS:*.targets.test' >"gateway-leaf.ext"
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
  -subj '/CN=*.targets.test' \
  -keyout "gateway-key.pem" -out "gateway.csr"
openssl x509 -req -in "gateway.csr" \
  -CA "gateway-ca.pem" -CAkey "gateway-ca-key.pem" \
  -set_serial "0x$(openssl rand -hex 16)" -days "$days" \
  -extfile "gateway-leaf.ext" -out "gateway-leaf.pem"
cat "gateway-leaf.pem" "gateway-ca.pem" \
  >"gateway-chain.pem"
