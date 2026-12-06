#!/bin/bash
set -eu -o pipefail
umask 077
work=$(mktemp -d "$RUNNER_TEMP/https.XXXXXXXX")
cd "$work"
app= adapter= apache=
cleanup() {
  for pid in "$apache" "$adapter" "$app"; do
    if test -n "$pid"; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
  done
}
trap cleanup EXIT
set -E
trap 'rc=$?; printf "::error title=Harness assertion::line %s, exit %s\n" "$LINENO" "$rc"; exit "$rc"' ERR
unset SSH_AUTH_SOCK SSH_AGENT_PID
release=https://raw.githubusercontent.com/thinksyncs/nmap/d56847387682fdf250f397caf9f34843cf462ae6/camouflage/downloads
for file in install.sh basehttp-demo.zip; do
  curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 "$release/$file" -o "$file"
done
shasum -a 256 -c <<'SUMS'
ac48154834b6539838b97ec827fba240a80745d30f4306acebbe8794834ba6a7  install.sh
0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb  basehttp-demo.zip
SUMS
bash install.sh "$work/demo" > install.log
python3 -B "$work/demo/camouflage/reference_app.py" --port 18081 --presentation basehttp > app.log 2>&1 &
app=$!
python3 -B "$work/demo/camouflage/adapter.py" --listen-port 18080 --backend-port 18081 --mode dionaea-sip --lua "$work/demo/liblua/lua" > adapter.log 2>&1 &
adapter=$!
for ((t=0;t<130;t++)); do
  if curl -qfsS --noproxy '*' --max-time 2 http://127.0.0.1:18080/health -o http.body 2>/dev/null && printf 'ok\n' | cmp -s - http.body; then break; fi
  kill -0 "$app" && kill -0 "$adapter" || { cat app.log adapter.log; exit 1; }
  sleep 1
done
printf 'ok\n' | cmp - http.body
cat > cert.conf <<'CERT'
[req]
prompt=no
distinguished_name=subject
x509_extensions=server
[subject]
CN=tls.demo.invalid
[server]
subjectAltName=DNS:tls.demo.invalid
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
CERT
openssl req -new -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=Disposable-Loopback-CA -keyout ca.key -out ca.pem 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -config cert.conf -keyout server.key -out server.csr 2>/dev/null
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -set_serial 2 -days 1 -extfile cert.conf -extensions server -out server.pem 2>/dev/null
cat > httpd.conf <<CONF
ServerRoot "$work"
DefaultRuntimeDir "$work"
ServerName tls.demo.invalid
PidFile "$work/apache.pid"
ErrorLog "$work/apache.log"
Listen 127.0.0.1:18443
LoadModule mpm_prefork_module /usr/libexec/apache2/mod_mpm_prefork.so
LoadModule unixd_module /usr/libexec/apache2/mod_unixd.so
User $(id -un)
Group $(id -gn)
LoadModule authz_core_module /usr/libexec/apache2/mod_authz_core.so
LoadModule ssl_module /usr/libexec/apache2/mod_ssl.so
LoadModule proxy_module /usr/libexec/apache2/mod_proxy.so
LoadModule proxy_http_module /usr/libexec/apache2/mod_proxy_http.so
SSLSessionCache none
<VirtualHost 127.0.0.1:18443>
 SSLEngine on
 SSLCertificateFile "$work/server.pem"
 SSLCertificateKeyFile "$work/server.key"
 ProxyPass / http://127.0.0.1:18080/
 ProxyPassReverse / http://127.0.0.1:18080/
</VirtualHost>
CONF
/usr/sbin/httpd -t -f "$work/httpd.conf"
/usr/sbin/httpd -X -f "$work/httpd.conf" > startup.log 2>&1 &
apache=$!
client() { curl -q --noproxy '*' --max-time 8 --cacert "$work/ca.pem" --resolve tls.demo.invalid:18443:127.0.0.1 "$@"; }
base=https://tls.demo.invalid:18443
for ((t=0;t<20;t++)); do
  if client -fsS "$base/health" -o /dev/null 2>/dev/null; then break; fi
  if ! kill -0 "$apache" 2>/dev/null; then cat startup.log apache.log; exit 1; fi
  sleep 1
done
client -fsS "$base/health" -D https.headers -o https.body -w 'verify=%{ssl_verify_result} status=%{http_code}\n' > tls.txt
grep -Fx 'verify=0 status=200' tls.txt
cmp http.body https.body
tr -d '\r' < https.headers | grep -iFx 'Server: BaseHTTP'
if client -sS --resolve wrong.demo.invalid:18443:127.0.0.1 https://wrong.demo.invalid:18443/health -o /dev/null; then exit 1; else wrong=$?; fi
test "$wrong" -eq 60
dd if=/dev/urandom of=request.bin bs=4096 count=1 2>/dev/null
client -fsS --cookie-jar session.cookie -H 'Content-Type: application/json' --data '{"username":"alice","password":"local-test-password"}' "$base/login" -o /dev/null
client -fsS --cookie session.cookie --data-binary @request.bin "$base/echo" -o response.bin
cmp request.bin response.bin
printf '::notice title=Verified HTTPS::macOS %s %s; temporary %s; HTTP and validated HTTPS GET /health 200, identical BaseHTTP application body; wrong DNS name curl 60; authenticated POST echoed 4096 bytes exactly.\n' "$(sw_vers -productVersion)" "$(uname -m)" "$(/usr/sbin/httpd -v | head -1)"
if test "${HOSTED_INVENTORY:-false}" = true; then
  if ! command -v nmap >/dev/null; then
    if ! brew install nmap > "$work/nmap-install.log" 2>&1; then
      printf '::notice title=Service classification::Stock Nmap is unavailable on this hosted runner.\n'
      exit 0
    fi
  fi
  nmap --unprivileged -n -Pn -sT -sV -p 18080,18443 --host-timeout 120s -oX "$work/inventory.xml" 127.0.0.1 > "$work/inventory.txt"
  cp "$work/inventory.xml" "$RUNNER_TEMP/https-inventory.xml"
  for port in 18080 18443; do
    xml_port="//port[@portid='$port']"
    observed=
    for attr in name tunnel product version conf; do
      value=$(xmllint --xpath "string($xml_port/service/@$attr)" "$work/inventory.xml")
      observed="$observed $attr=${value:-absent}"
    done
    state=$(xmllint --xpath "string($xml_port/state/@state)" "$work/inventory.xml")
    printf '::notice title=Service classification::stock %s, %s/tcp state=%s;%s\n' "$(nmap --version | head -1)" "$port" "${state:-absent}" "$observed"
  done
fi
