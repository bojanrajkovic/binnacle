#!/usr/bin/env bash
# An exec credential plugin for the cert-admin context. Each run signs a new client certificate
# with the kind cluster's CA and prints it as an ExecCredential. The certificate expires after
# LIFETIME seconds, so Binnacle has to run the plugin again while a window stays open.
#
# Usage: cert-plugin.sh OPENSSL CA_DIR USERNAME LIFETIME
# OPENSSL must be OpenSSL 3.4 or newer, which added -not_after. up.sh checks the version.
set -euo pipefail

openssl=$1
ca=$2
username=$3
lifetime=$4

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
expiry=$(($(date +%s) + lifetime))

"$openssl" req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$username" \
  -keyout "$work/key.pem" -out "$work/csr.pem" 2>/dev/null
"$openssl" x509 -req -in "$work/csr.pem" -CA "$ca/ca.crt" -CAkey "$ca/ca.key" \
  -not_after "$(date -u -r "$expiry" +%Y%m%d%H%M%SZ)" -out "$work/cert.pem" 2>/dev/null

# Joins a PEM file's lines with \n escapes so the file fits in a JSON string.
escaped() { awk '{ printf "%s\\n", $0 }' "$1"; }
printf '{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"clientCertificateData":"%s","clientKeyData":"%s","expirationTimestamp":"%s"}}\n' \
  "$(escaped "$work/cert.pem")" "$(escaped "$work/key.pem")" "$(date -u -r "$expiry" +%Y-%m-%dT%H:%M:%SZ)"
