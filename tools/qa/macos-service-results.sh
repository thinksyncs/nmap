#!/bin/bash
set -eu -o pipefail
umask 077
measure() {
  tag=$1
  port=$2
  file="$RUNNER_TEMP/macinventory-$tag.xml"
  nmap --unprivileged -n -Pn -sT -sV -p "$port" --host-timeout 120s -oX "$file" 127.0.0.1
  record="//port[@portid='$port']"
  state=$(xmllint --xpath "string($record/state/@state)" "$file")
  fields=
  for attr in name tunnel product version conf; do
    val=$(xmllint --xpath "string($record/service/@$attr)" "$file")
    fields="$fields $attr=${val:-absent}"
  done
  printf '::notice title=Mac Nmap %s::macOS %s %s; %s/tcp state=%s;%s\n' "$tag" "$(sw_vers -productVersion)" "$(uname -m)" "$port" "${state:-absent}" "$fields"
  test "$state" = open
}
case "$1" in
ftp) measure "ftp-$2" 19221 ;;
demo)
  measure ssh 2222
  if ! command -v haproxy >/dev/null; then
    printf '::notice title=TCP TLS control::HAProxy unavailable on this runner.\n'
    exit 0
  fi
  work=$(mktemp -d "$RUNNER_TEMP/tls-tcp.XXXXXXXX")
  cd "$work"
  cat > cert.conf <<'CERT'
[req]
prompt=no
distinguished_name=subject
[subject]
CN=tcp.demo.invalid
[server]
subjectAltName=DNS:tcp.demo.invalid
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
CERT
  openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=Disposable-Loopback-CA -keyout ca.key -out ca.pem 2>/dev/null
  openssl req -new -newkey rsa:2048 -nodes -config cert.conf -keyout server.key -out server.csr 2>/dev/null
  openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -set_serial 2 -days 1 -extfile cert.conf -extensions server -out server.pem 2>/dev/null
  cat server.pem server.key > local.pem
  cat > local.cfg <<HAPROXY
global
    maxconn 48
defaults
    mode tcp
    timeout client 30s
    timeout server 30s
    timeout connect 5s
frontend tls
    bind 127.0.0.1:18444 ssl crt $work/local.pem
    default_backend localapp
backend localapp
    server app 127.0.0.1:18080
HAPROXY
  haproxy -c -f local.cfg
  haproxy -db -f local.cfg > local.log 2>&1 &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :' EXIT
  client() { curl -q --noproxy '*' --max-time 8 --cacert ca.pem --resolve tcp.demo.invalid:18444:127.0.0.1 "$@"; }
  base=https://tcp.demo.invalid:18444
  for ((i=0;i<20;i++)); do
    if client -fsS "$base/health" -o /dev/null 2>/dev/null; then break; fi
    kill -0 "$pid" || { cat local.log; exit 1; }; sleep 1
  done
  client -fsS "$base/health" -D headers -o health -w 'verify=%{ssl_verify_result} status=%{http_code}\n' > validation
  grep -Fx 'verify=0 status=200' validation
  printf 'ok\n' | cmp - health
  tr -d '\r' < headers | grep -iFx 'Server: BaseHTTP'
  if client -sS --resolve wrong.demo.invalid:18444:127.0.0.1 https://wrong.demo.invalid:18444/health -o /dev/null; then exit 1; else wrong=$?; fi
  test "$wrong" -eq 60
  dd if=/dev/urandom of=payload bs=4096 count=1 2>/dev/null
  client -fsS -c cookies -H 'Content-Type: application/json' --data '{"username":"alice","password":"local-test-password"}' "$base/login" -o /dev/null
  client -fsS -b cookies --data-binary @payload "$base/echo" -o echo
  cmp payload echo
  printf '::notice title=TCP TLS application::%s; valid hostname 200, wrong hostname curl 60, authenticated 4096 bytes matched through stock HAProxy in TCP mode.\n' "$(haproxy -v | head -1)"
  measure https-tcp 18444
  ;;
*) exit 2 ;;
esac
