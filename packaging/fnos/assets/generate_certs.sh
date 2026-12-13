#!/bin/bash
# Generate the CrossDesk self-signed certificate used by both the signaling
# service and the bundled TURN server.
#
# Usage: generate_certs.sh <SERVER_IP> [OUTPUT_DIR] [EXTRA_IP...]
set -e

if [ "$#" -lt 1 ]; then
    echo "Usage: $0 <SERVER_IP> [OUTPUT_DIR] [EXTRA_IP...]" >&2
    exit 1
fi

SERVER_IP="$1"
OUTPUT_DIR="${2:-$(pwd)}"
shift 2 2>/dev/null || shift 1
EXTRA_IPS="$*"

mkdir -p "$OUTPUT_DIR"
cd "$OUTPUT_DIR"
OUTPUT_DIR="$(pwd)"

ROOT_KEY="$OUTPUT_DIR/api.crossdesk.cn_root.key"
ROOT_CERT="$OUTPUT_DIR/api.crossdesk.cn_root.crt"
SERVER_KEY="$OUTPUT_DIR/api.crossdesk.cn.key"
SERVER_CSR="$OUTPUT_DIR/api.crossdesk.cn.csr"
SERVER_CERT="$OUTPUT_DIR/api.crossdesk.cn_bundle.crt"
FULLCHAIN_CERT="$OUTPUT_DIR/api.crossdesk.cn_fullchain.crt"
SAN_CONF="$OUTPUT_DIR/san.cnf"

SUBJ="/C=CN/ST=Zhejiang/L=Hangzhou/O=CrossDesk/OU=CrossDesk/CN=$SERVER_IP"

SAN_ENTRIES="IP:$SERVER_IP"
for ip in $EXTRA_IPS; do
    [ -n "$ip" ] || continue
    case ",$SAN_ENTRIES," in
        *",IP:$ip,"*) ;;
        *) SAN_ENTRIES="$SAN_ENTRIES,IP:$ip" ;;
    esac
done
SAN_ENTRIES="$SAN_ENTRIES,DNS:localhost"

echo "Generating root private key..."
openssl genrsa -out "$ROOT_KEY" 4096

echo "Generating self-signed root certificate..."
openssl req -x509 -new -nodes -key "$ROOT_KEY" -sha256 -days 3650 -out "$ROOT_CERT" \
  -subj "$SUBJ Root CA" -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" -addext "subjectKeyIdentifier=hash"

echo "Generating server private key..."
openssl genrsa -out "$SERVER_KEY" 2048

echo "Generating server CSR..."
openssl req -new -key "$SERVER_KEY" -out "$SERVER_CSR" -subj "$SUBJ"

cat > "$SAN_CONF" <<EOL
[ req ]
default_bits = 2048
distinguished_name = req_distinguished_name
req_extensions = req_ext
prompt = no

[ req_distinguished_name ]
C = CN
ST = Zhejiang
L = Hangzhou
O = CrossDesk
OU = CrossDesk
CN = $SERVER_IP

[ req_ext ]
basicConstraints = critical,CA:FALSE
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = $SAN_ENTRIES
EOL

echo "Signing server certificate with root certificate..."
openssl x509 -req -in "$SERVER_CSR" -CA "$ROOT_CERT" -CAkey "$ROOT_KEY" -CAcreateserial \
  -out "$SERVER_CERT" -days 825 -sha256 -extfile "$SAN_CONF" -extensions req_ext

cat "$SERVER_CERT" "$ROOT_CERT" > "$FULLCHAIN_CERT"
cp "$FULLCHAIN_CERT" "$SERVER_CERT"

# Keep the root key so later config changes can reissue the server certificate
# without forcing every client to import a new root CA.
rm -f "$ROOT_CERT.srl" "$ROOT_CERT.srl.tmp" "$SAN_CONF" "$SERVER_CSR" "$FULLCHAIN_CERT"
chmod 600 "$ROOT_KEY" "$SERVER_KEY"
chmod 644 "$ROOT_CERT" "$SERVER_CERT"

echo "Generation complete. Certificates saved to: $OUTPUT_DIR"
echo "  Client root certificate: $ROOT_CERT"
echo "  Server private key: $SERVER_KEY"
echo "  Server certificate: $SERVER_CERT"
