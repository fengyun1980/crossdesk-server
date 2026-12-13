#!/bin/bash
# Reissue the server certificate with the existing local root CA, so clients can
# keep trusting the root certificate they already imported.
#
# Usage: renew_server_cert.sh <CERT_DIR> <PRIMARY_IP> [EXTRA_IP...]
set -e

if [ "$#" -lt 2 ]; then
    echo "Usage: $0 <CERT_DIR> <PRIMARY_IP> [EXTRA_IP...]" >&2
    exit 1
fi

OUTPUT_DIR="$1"
SERVER_IP="$2"
shift 2
EXTRA_IPS="$*"

ROOT_KEY="$OUTPUT_DIR/api.crossdesk.cn_root.key"
ROOT_CERT="$OUTPUT_DIR/api.crossdesk.cn_root.crt"
SERVER_KEY="$OUTPUT_DIR/api.crossdesk.cn.key"
SERVER_CSR="$OUTPUT_DIR/api.crossdesk.cn.csr"
SERVER_CERT="$OUTPUT_DIR/api.crossdesk.cn_bundle.crt"
FULLCHAIN_CERT="$OUTPUT_DIR/api.crossdesk.cn_fullchain.crt"
SAN_CONF="$OUTPUT_DIR/san.cnf"
SERIAL="$OUTPUT_DIR/api.crossdesk.cn_root.srl"

if [ ! -s "$ROOT_KEY" ] || [ ! -s "$ROOT_CERT" ]; then
    echo "root CA not found in $OUTPUT_DIR" >&2
    exit 2
fi

for ip in "$SERVER_IP" $EXTRA_IPS; do
    case "$ip" in
        ""|*[!0-9a-fA-F:.]*) echo "invalid IP: $ip" >&2; exit 1 ;;
    esac
done

SAN_ENTRIES="IP:$SERVER_IP"
for ip in $EXTRA_IPS; do
    case ",$SAN_ENTRIES," in
        *",IP:$ip,"*) ;;
        *) SAN_ENTRIES="$SAN_ENTRIES,IP:$ip" ;;
    esac
done
SAN_ENTRIES="$SAN_ENTRIES,DNS:localhost"

SUBJ="/C=CN/ST=Zhejiang/L=Hangzhou/O=CrossDesk/OU=CrossDesk/CN=$SERVER_IP"

umask 077
openssl genrsa -out "$SERVER_KEY.new" 2048
openssl req -new -key "$SERVER_KEY.new" -out "$SERVER_CSR" -subj "$SUBJ"

cat > "$SAN_CONF" <<EOL
[ req_ext ]
basicConstraints = critical,CA:FALSE
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = $SAN_ENTRIES
EOL

openssl x509 -req -in "$SERVER_CSR" -CA "$ROOT_CERT" -CAkey "$ROOT_KEY" \
  -CAserial "$SERIAL" -CAcreateserial \
  -out "$SERVER_CERT.new" -days 825 -sha256 -extfile "$SAN_CONF" -extensions req_ext

cat "$SERVER_CERT.new" "$ROOT_CERT" > "$FULLCHAIN_CERT"
mv -f "$SERVER_KEY.new" "$SERVER_KEY"
mv -f "$FULLCHAIN_CERT" "$SERVER_CERT"
rm -f "$SAN_CONF" "$SERVER_CSR" "$SERVER_CERT.new"

chmod 600 "$SERVER_KEY"
chmod 644 "$SERVER_CERT" "$ROOT_CERT"

echo "Server certificate renewed for: $SAN_ENTRIES"
