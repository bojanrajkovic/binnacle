#!/usr/bin/env bash
# Creates the binnacle-test kind cluster with Dex as its OIDC provider, and writes a kubeconfig with
# five contexts to build/kind/kubeconfig:
#
#   kind-binnacle-test  the cluster admin, with kind's client certificate
#   oidc-admin          admin@binnacle.test through kubelogin, bound to cluster-admin
#   oidc-viewer         viewer@binnacle.test through kubelogin, bound to view
#   oidc-service        the client binnacle-service through kubelogin, bound to view
#   cert-admin          cert-admin@binnacle.test with 2-minute client certificates from
#                       cert-plugin.sh, bound to cluster-admin
#
# Running it again on a running cluster rewrites the kubeconfig and reapplies the manifests.
# It reads and writes build/kind/kubeconfig only, never ~/.kube/config.
set -euo pipefail

name=binnacle-test
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out="$root/build/kind"
kubeconfig="$out/kubeconfig"
issuer=https://localhost:32000/dex

tool() { mise which "$1" 2>/dev/null || command -v "$1" || { echo "✗ $1 not found. Run 'mise install' in $root." >&2; exit 1; }; }
kind=$(tool kind)
kubectl=$(tool kubectl)
kubelogin=$(tool kubelogin)
docker=$(command -v docker) || { echo "✗ docker not found." >&2; exit 1; }
openssl=$(command -v openssl)
"$openssl" x509 -help 2>&1 | grep -q -- -not_after \
  || { echo "✗ $openssl is older than OpenSSL 3.4. Run 'brew install openssl@3'." >&2; exit 1; }

mkdir -p "$out/auth" "$out/tls"

# Makes a test CA on the first run only. The running API server trusts this CA and would reject
# certificates signed by a new one.
if [[ ! -f "$out/tls/ca.crt" ]]; then
  echo "→ making the test CA"
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=binnacle-test CA" \
    -keyout "$out/tls/ca.key" -out "$out/tls/ca.crt" 2>/dev/null
fi

# Makes a new certificate for Dex on every run, because Dex's certificate expires after a
# year. iOS and macOS reject a
# server certificate that's valid for more than 825 days or that isn't marked for server use.
openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" \
  -keyout "$out/tls/tls.key" -out "$out/tls/tls.csr" 2>/dev/null
printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\n' > "$out/tls/san.ext"
openssl x509 -req -days 365 -in "$out/tls/tls.csr" -CA "$out/tls/ca.crt" -CAkey "$out/tls/ca.key" \
  -CAcreateserial -extfile "$out/tls/san.ext" -out "$out/tls/tls.crt" 2>/dev/null

# Writes the API server's authentication config. The API server reloads this file when it changes.
# The config trusts tokens from Dex and builds each username from an "oidc:" prefix and the token's
# email claim. A token from the client credentials grant doesn't include an email claim, so the
# config uses the client ID instead.
{
  cat <<EOF
apiVersion: apiserver.config.k8s.io/v1
kind: AuthenticationConfiguration
jwt:
  - issuer:
      url: $issuer
      audiences: [binnacle, binnacle-service]
      audienceMatchPolicy: MatchAny
      certificateAuthority: |
EOF
  sed 's/^/        /' "$out/tls/ca.crt"
  cat <<EOF
    claimMappings:
      username:
        expression: >-
          'oidc:' + (has(claims.email) && claims.email_verified ? claims.email : claims.aud)
EOF
} > "$out/auth/authentication.yaml"

if "$kind" get clusters | grep -qx "$name"; then
  echo "→ $name is already running"
  "$kind" get kubeconfig --name "$name" > "$kubeconfig"
else
  echo "→ creating $name"
  sed "s|@AUTH_DIR@|$out/auth|" "$here/cluster.yaml" > "$out/cluster.yaml"
  "$kind" create cluster --name "$name" --config "$out/cluster.yaml" --kubeconfig "$kubeconfig" --wait 120s
fi

k() { "$kubectl" --kubeconfig "$kubeconfig" --context "kind-$name" "$@"; }

# Copies the cluster's CA out of the kind node, so cert-plugin.sh can sign client certificates
# with it.
mkdir -p "$out/cluster-ca"
"$docker" exec "$name-control-plane" cat /etc/kubernetes/pki/ca.crt > "$out/cluster-ca/ca.crt"
(umask 077 && "$docker" exec "$name-control-plane" cat /etc/kubernetes/pki/ca.key > "$out/cluster-ca/ca.key")

echo "→ starting Dex"
k create namespace dex --dry-run=client -o yaml | k apply -f - > /dev/null
k -n dex create secret tls dex-tls --cert "$out/tls/tls.crt" --key "$out/tls/tls.key" \
  --dry-run=client -o yaml | k apply -f - > /dev/null
k apply -f "$here/dex.yaml" -f "$here/rbac.yaml" > /dev/null
# Dex reads its config and certificate only when it starts.
k -n dex rollout restart deployment/dex > /dev/null
k -n dex rollout status deployment/dex --timeout 120s > /dev/null

for _ in $(seq 60); do
  curl -sf --cacert "$out/tls/ca.crt" "$issuer/.well-known/openid-configuration" > /dev/null && break
  sleep 1
done
curl -sf --cacert "$out/tls/ca.crt" "$issuer/.well-known/openid-configuration" > /dev/null \
  || { echo "✗ Dex isn't responding at $issuer" >&2; exit 1; }

# Dex keeps its signing keys in memory, so the API server rejects tokens that an earlier Dex pod
# signed.
rm -rf "$out/cache"

# Adds a context and a user that signs in through kubelogin. The first argument names both, and the
# rest are extra arguments for kubelogin.
add_oidc_context() {
  local context=$1 args=()
  shift
  for arg in "$@"; do args+=(--exec-arg "$arg"); done
  "$kubectl" --kubeconfig "$kubeconfig" config set-credentials "$context" \
    --exec-api-version client.authentication.k8s.io/v1 \
    --exec-interactive-mode Never \
    --exec-command "$kubelogin" \
    --exec-arg get-token \
    --exec-arg "--oidc-issuer-url=$issuer" \
    --exec-arg "--certificate-authority=$out/tls/ca.crt" \
    "${args[@]}" > /dev/null
  "$kubectl" --kubeconfig "$kubeconfig" config set-context "$context" \
    --cluster "kind-$name" --user "$context" > /dev/null
}

# Adds a user and a context for each Dex user. kubelogin signs in with the password grant, so no
# browser opens. It caches tokens in build/kind/cache/<user>.
for user in admin viewer; do
  add_oidc_context "oidc-$user" --oidc-client-id=binnacle --oidc-client-secret=binnacle-test-secret \
    --oidc-extra-scope=email --grant-type=password "--username=$user@binnacle.test" --password=binnacle \
    "--token-cache-dir=$out/cache/$user"
done
add_oidc_context oidc-service --oidc-client-id=binnacle-service --oidc-client-secret=binnacle-service-secret \
  --grant-type=client-credentials "--token-cache-dir=$out/cache/service"

"$kubectl" --kubeconfig "$kubeconfig" config set-credentials cert-admin \
  --exec-api-version client.authentication.k8s.io/v1 \
  --exec-interactive-mode Never \
  --exec-command "$here/cert-plugin.sh" \
  --exec-arg "$openssl" \
  --exec-arg "$out/cluster-ca" \
  --exec-arg cert-admin@binnacle.test \
  --exec-arg 120 > /dev/null
"$kubectl" --kubeconfig "$kubeconfig" config set-context cert-admin \
  --cluster "kind-$name" --user cert-admin > /dev/null

echo "→ checking the plugin users"
# The API server retries Dex's discovery document every 10 seconds until a fetch succeeds, and
# OIDC requests fail until then. The API server also takes up to a minute to reload a changed
# authentication config. Wait for oidc-service to authenticate.
for _ in $(seq 90); do
  "$kubectl" --kubeconfig "$kubeconfig" --context oidc-service auth whoami > /dev/null 2>&1 && break
  sleep 1
done
for context in oidc-admin oidc-viewer oidc-service cert-admin; do
  "$kubectl" --kubeconfig "$kubeconfig" --context "$context" auth whoami -o jsonpath='{.status.userInfo.username}'
  echo
done
echo "✓ KUBECONFIG=$kubeconfig"
