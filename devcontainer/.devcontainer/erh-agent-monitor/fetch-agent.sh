#!/bin/sh
# Downloads the ERH Agent Monitor agent from its server and checks it
# against the release's signed checksums before anything runs it. For setup
# scripts that start the agent without install.sh: the GitHub Action, and
# the Cursor and Claude Code hooks that are copied into users' repositories.
#
#   fetch-agent.sh --url https://<server>/api -o <file> [--token-file <file>]
#
# Every run, it fetches the release's SHA256SUMS, SHA256SUMS.sig and RELEASE
# from the server, checks the signature against the release public key next
# to this script (release-key.pem, or --release-key), and accepts the agent
# only if its sha256 is the one that signed list gives for this architecture.
# RELEASE (listed there too) must not have expired. So a server deploy of a
# new signed release just works, with nothing to edit, and anything that
# isn't a release signed by that key (a swapped binary, a forged list, a
# server serving someone else's build) is refused. Nothing it accepts comes
# from the server unsigned. This is install.sh's check, without installing.
#
# --sha256 <hash> (HEIMDALL_AGENT_SHA256 in the hooks and agent-sha256 in the
# Action) is an optional strict pin on top: the signed release must also be
# exactly that binary. With a pin, a server deploy stops new starts until the
# pin is changed: that is what a pin is for.
#
# --token-file <file>: the enrollment token, sent as an Authorization header
# (the server serves the agent only with credentials). It goes to curl in a
# config file, never on the command line or in a URL, and only to --url
# itself: an --agent-url elsewhere (a mirror) doesn't get it.
#
# --cached <file>: a copy from an earlier run (e.g. a VM snapshot). It is
# used instead of a download only if it is the signed release's binary; the
# signed list is fetched and checked either way.
#
# --agent-url <url>: download the binary from there instead (a mirror). The
# signed list still comes from --url, so the binary is checked the same way.
#
# --allow-http permits a plain-http --url (dev and test stacks); the
# signature is checked all the same.
#
# Messages name what was fetched by its path (/v1/agent/x86_64), never the
# server's address: in a public repository a CI job's log is public.
#
# Exit status: 0 the agent is in <file>, checked; 1 refused (a signature or
# checksum mismatch, an expired release, a pin that doesn't match: <file> is
# left alone); 2 usage; 3 the server couldn't be reached or refused the
# download.
set -eu

URL=""
OUT=""
ARCH=""
AGENT_URL=""
PIN=""
TOKEN_FILE=""
KEY_FILE=""
CACHED=""
ALLOW_HTTP=""

HERE=$(cd "$(dirname "$0")" && pwd)

die() {
    echo "fetch-agent: $*" >&2
    exit 1
}
refuse() {
    echo "fetch-agent: REFUSED: $*; not using the agent" >&2
    exit 1
}
unreachable() {
    echo "fetch-agent: $*" >&2
    exit 3
}
usage() {
    echo "usage: fetch-agent.sh --url <server API URL> -o <file> [--arch <arch>] [--token-file <file>] [--sha256 <hash>] [--cached <file>] [--agent-url <url>] [--release-key <file>] [--allow-http]" >&2
    exit 2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --url) [ $# -ge 2 ] || usage; URL=$2; shift 2 ;;
        -o|--out) [ $# -ge 2 ] || usage; OUT=$2; shift 2 ;;
        --arch) [ $# -ge 2 ] || usage; ARCH=$2; shift 2 ;;
        --agent-url) [ $# -ge 2 ] || usage; AGENT_URL=$2; shift 2 ;;
        --sha256) [ $# -ge 2 ] || usage; PIN=$2; shift 2 ;;
        --token-file) [ $# -ge 2 ] || usage; TOKEN_FILE=$2; shift 2 ;;
        --release-key) [ $# -ge 2 ] || usage; KEY_FILE=$2; shift 2 ;;
        --cached) [ $# -ge 2 ] || usage; CACHED=$2; shift 2 ;;
        --allow-http) ALLOW_HTTP=1; shift ;;
        *) usage ;;
    esac
done
[ -n "$URL" ] && [ -n "$OUT" ] || usage
URL=${URL%/}
for u in "$URL" ${AGENT_URL:+"$AGENT_URL"}; do
    case "$u" in
        https://*) ;;
        http://*) [ -n "$ALLOW_HTTP" ] || die "$u must be https:// (--allow-http for a dev stack)" ;;
        *) die "not an http(s) URL: $u" ;;
    esac
done
PIN=$(printf '%s' "$PIN" | tr 'A-F' 'a-f')
case "$PIN" in
    "") ;;
    *[!0-9a-f]*) die "--sha256 is not a sha256 (64 hex digits): $PIN" ;;
    *) [ ${#PIN} -eq 64 ] || die "--sha256 is not a sha256 (64 hex digits): $PIN" ;;
esac
if [ -z "$ARCH" ]; then
    case "$(uname -m)" in
        x86_64|amd64) ARCH=x86_64 ;;
        aarch64|arm64) ARCH=aarch64 ;;
        *) die "unsupported architecture: $(uname -m)" ;;
    esac
fi
case "$ARCH" in x86_64|aarch64) ;; *) die "unsupported architecture: $ARCH" ;; esac
[ -n "$AGENT_URL" ] || AGENT_URL="$URL/v1/agent/$ARCH"
KEY_FILE=${KEY_FILE:-$HERE/release-key.pem}
[ -r "$KEY_FILE" ] || die "no release public key at $KEY_FILE (--release-key <file>)"
grep -q -- "-----BEGIN PUBLIC KEY-----" "$KEY_FILE" || die "$KEY_FILE is not a PEM public key"
for tool in curl sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
chmod 0700 "$TMP"

# The token, as a curl config file (0600): not in argv, not in a URL
AUTH=/dev/null
if [ -n "$TOKEN_FILE" ]; then
    [ -r "$TOKEN_FILE" ] || die "can't read --token-file $TOKEN_FILE"
    (umask 077; printf 'header = "Authorization: Bearer %s"\n' "$(tr -cd 'A-Za-z0-9_-' <"$TOKEN_FILE")" >"$TMP/auth")
    AUTH=$TMP/auth
fi

# What to call a URL in messages: its path on the server, never the
# server's address (a public repository's job log is public)
name_of() {
    case "$1" in
        "$URL"/*) printf '%s' "${1#"$URL"}" ;;
        *) printf 'the --agent-url mirror' ;;
    esac
}

# download <url> <file> <curl config>
download() {
    case "$1" in
        https://*) set -- "$@" --proto '=https' --tlsv1.2 ;;
    esac
    _url=$1 _out=$2 _cfg=$3
    shift 3
    if ! curl -fsSL --retry 3 -K "$_cfg" "$@" -o "$_out" "$_url" 2>"$TMP/curl.err"; then
        if grep -q 'error: 401' "$TMP/curl.err"; then
            unreachable "the server refused $(name_of "$_url") (401): the enrollment token is missing, expired or revoked"
        fi
        unreachable "can't download $(name_of "$_url"): $(tail -n 1 "$TMP/curl.err" | sed 's#https\{0,1\}://[^ ]*#<url>#g')"
    fi
}

# Ed25519 (RFC 8032, section 5.1.7) verification for hosts whose openssl
# can't do it: python3 with only its standard library. Verification only, so
# constant time doesn't matter. It accepts exactly what openssl accepts for
# this key: a canonical S (< L), R and A that decode to curve points, and
# [S]B = R + [k]A. Arguments: public key PEM, message, signature; exit 0 only
# on a good signature.
ED25519_VERIFY='
import base64, hashlib, sys
p = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
d = -121665 * pow(121666, p - 2, p) % p
SQRT_M1 = pow(2, (p - 1) // 4, p)

def add(P, Q):
    A = (P[1] - P[0]) * (Q[1] - Q[0]) % p
    B = (P[1] + P[0]) * (Q[1] + Q[0]) % p
    C = 2 * P[3] * Q[3] * d % p
    D = 2 * P[2] * Q[2] % p
    E, F, G, H = B - A, D - C, D + C, B + A
    return (E * F % p, G * H % p, F * G % p, E * H % p)

def mul(s, P):
    Q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            Q = add(Q, P)
        P = add(P, P)
        s >>= 1
    return Q

def same(P, Q):
    return (P[0] * Q[2] - Q[0] * P[2]) % p == 0 and (P[1] * Q[2] - Q[1] * P[2]) % p == 0

def recover_x(y, sign):
    if y >= p:
        return None
    x2 = (y * y - 1) * pow(d * y * y + 1, p - 2, p) % p
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (p + 3) // 8, p)
    if (x * x - x2) % p != 0:
        x = x * SQRT_M1 % p
    if (x * x - x2) % p != 0:
        return None
    if (x & 1) != sign:
        x = p - x
    return x

def decode(b):
    y = int.from_bytes(b, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    x = recover_x(y, sign)
    return None if x is None else (x, y, 1, x * y % p)

GY = 4 * pow(5, p - 2, p) % p
B = (recover_x(GY, 0), GY, 1, recover_x(GY, 0) * GY % p)

lines = open(sys.argv[1]).read().split("\n")
der = base64.b64decode("".join(l.strip() for l in lines if not l.strip().startswith("-----")))
PREFIX = bytes.fromhex("302a300506032b6570032100")
if len(der) != 44 or der[:12] != PREFIX:
    sys.exit("not an ed25519 public key")
pub = der[12:]
msg = open(sys.argv[2], "rb").read()
sig = open(sys.argv[3], "rb").read()
if len(sig) != 64:
    sys.exit(1)
A = decode(pub)
R = decode(sig[:32])
S = int.from_bytes(sig[32:], "little")
if A is None or R is None or S >= L:
    sys.exit(1)
k = int.from_bytes(hashlib.sha512(sig[:32] + pub + msg).digest(), "little") % L
sys.exit(0 if same(mul(S, B), add(R, mul(k, A))) else 1)
'

# verify_signature <public key PEM> <file> <signature>: openssl 3 where the
# host has it, the verifier above otherwise
verify_signature() {
    OPENSSL_VERSION=$(openssl version 2>/dev/null | cut -d' ' -f2) || OPENSSL_VERSION=""
    case "$OPENSSL_VERSION" in
        [3-9].*|[1-9][0-9].*)
            VERIFIED_WITH="openssl $OPENSSL_VERSION"
            openssl pkeyutl -verify -pubin -inkey "$1" -rawin -in "$2" -sigfile "$3" >/dev/null 2>&1
            return
            ;;
    esac
    for py in python3 /usr/libexec/platform-python; do
        if command -v "$py" >/dev/null 2>&1; then
            VERIFIED_WITH="$py; openssl ${OPENSSL_VERSION:-(none)} is older than 3.0"
            "$py" -I -c "$ED25519_VERIFY" "$1" "$2" "$3"
            return
        fi
    done
    die "can't check the release signature: this host has neither openssl 3.0 or newer nor python3"
}

# The key's id, as the server and dashboard show it: the first 8 bytes of
# the sha256 of the raw key
KEY_ID=$(grep -v -- '-----' "$KEY_FILE" | tr -d ' \r\n' | base64 -d 2>/dev/null | tail -c 32 | sha256sum | cut -c1-16) \
    || KEY_ID="?"

# The signed list, then what it says about this architecture's binary
download "$URL/v1/agent/SHA256SUMS" "$TMP/SHA256SUMS" "$AUTH"
download "$URL/v1/agent/SHA256SUMS.sig" "$TMP/SHA256SUMS.sig" "$AUTH"
# A web page instead (a --url without /api lands on the dashboard): say so,
# rather than calling it a bad signature
grep -Eq '^[0-9a-f]{64}  [^ ]+$' "$TMP/SHA256SUMS" \
    || unreachable "$(name_of "$URL/v1/agent/SHA256SUMS") is not a checksum list: is --url the server's API URL (https://<server>/api)?"
verify_signature "$KEY_FILE" "$TMP/SHA256SUMS" "$TMP/SHA256SUMS.sig" \
    || refuse "the server's SHA256SUMS is not signed by release key $KEY_ID ($KEY_FILE)"

# signed <name>: its sha256 in the signed list (exactly one line), or nothing
signed() {
    awk -v f="$1" 'NF == 2 && $2 == f { print $1; n++ } END { exit n == 1 ? 0 : 1 }' "$TMP/SHA256SUMS" || true
}
sha_of() {
    sha256sum "$1" | cut -d' ' -f1
}

FILE=heimdall-agent-linux-$ARCH
WANT=$(signed "$FILE")
[ -n "$WANT" ] || refuse "the signed SHA256SUMS lists no $FILE"

# The release's metadata: signed too, and not expired
WANT_META=$(signed RELEASE)
[ -n "$WANT_META" ] || refuse "the signed SHA256SUMS lists no RELEASE (a release from before release metadata)"
download "$URL/v1/agent/RELEASE" "$TMP/RELEASE" "$AUTH"
[ "$(sha_of "$TMP/RELEASE")" = "$WANT_META" ] || refuse "RELEASE does not match its signed checksum"
json_field() {
    sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",}]*\).*/\1/p" "$TMP/RELEASE" | head -n 1
}
VERSION=$(json_field version)
SERIAL=$(json_field serial)
EXPIRES=$(json_field expires)
case "$EXPIRES" in ""|*[!0-9]*) refuse "the release's RELEASE metadata can't be read" ;; esac
[ "$(date +%s)" -lt "$EXPIRES" ] \
    || refuse "release $VERSION expired on $(date -u -d "@$EXPIRES" +%F 2>/dev/null || echo "$EXPIRES"); its publisher has to sign it again"

if [ -n "$PIN" ] && [ "$PIN" != "$WANT" ]; then
    refuse "HEIMDALL_AGENT_SHA256 pins $PIN, but the server's signed release $VERSION is $WANT. Set the pin to the new release's sha256, or remove it to follow the server's signed releases"
fi

if [ -n "$CACHED" ] && [ -f "$CACHED" ] && [ "$(sha_of "$CACHED")" = "$WANT" ]; then
    FROM="cached $CACHED"
    if [ "$CACHED" != "$OUT" ]; then
        cp "$CACHED" "$TMP/agent"
    else
        chmod 0755 "$OUT"
    fi
else
    case "$AGENT_URL" in
        "$URL"/*) AGENT_AUTH=$AUTH ;;
        *) AGENT_AUTH=/dev/null ;;
    esac
    download "$AGENT_URL" "$TMP/agent" "$AGENT_AUTH"
    FROM="downloaded from $(name_of "$AGENT_URL")"
    GOT=$(sha_of "$TMP/agent")
    [ "$GOT" = "$WANT" ] \
        || refuse "the agent from $(name_of "$AGENT_URL") has sha256 $GOT, but the signed SHA256SUMS says $WANT"
fi
if [ -f "$TMP/agent" ]; then
    # Same directory as the target, so the rename is atomic
    cp "$TMP/agent" "$OUT.fetch-agent.tmp"
    chmod 0755 "$OUT.fetch-agent.tmp"
    mv -f "$OUT.fetch-agent.tmp" "$OUT"
fi
echo "fetch-agent: agent release $VERSION (serial $SERIAL)"
echo "fetch-agent:   signed by release key $KEY_ID ($VERIFIED_WITH)"
echo "fetch-agent:   sha256 $WANT${PIN:+ (= the pin)}"
echo "fetch-agent:   $FROM"
