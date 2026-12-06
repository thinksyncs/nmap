# HTTP camouflage reference for developers

This loopback demo runs a working HTTP application behind a small TCP adapter.
The adapter forwards ordinary HTTP to the application. When the first request is
a SIP OPTIONS request matching the Lua profile, the adapter sends a fixed
response associated with the Dionaea honeypot. The experiment measures what
Nmap reports and whether HTTP clients can still use the application.

For SSH, see the [managed OpenSSH package](native/managed-openssh/README.md)
or the [separate loopback SSH demo](SSH.md).

## Run the HTTP demo

Run the following commands from the root of the checkout. The demo needs
Python 3.9 or later, Lua 5.4, and two free loopback ports. The examples use
`curl` as the HTTP client.

1. Start the application in one terminal.

   ```sh
   python3 camouflage/reference_app.py --port 18081 --presentation basehttp
   ```

2. Start the adapter in a second terminal. This command looks for `lua5.4` or
   `lua` on your path. If you built the test runtime below, you can omit
   `--lua` and its argument.

   ```sh
   python3 camouflage/adapter.py --listen-port 8081 --backend-port 18081 \
     --mode dionaea-sip --lua "$(command -v lua5.4 || command -v lua)"
   ```

3. In a third terminal, check the application through the adapter. The second
   request asks the application which methods a browser may use on `/state`.

   ```sh
   curl -i http://127.0.0.1:8081/health
   curl -i -X OPTIONS http://127.0.0.1:8081/state \
     -H 'Origin: https://client.example.test' \
     -H 'Access-Control-Request-Method: PUT' \
     -H 'Access-Control-Request-Headers: Content-Type'
   ```

With `basehttp`, both responses retain the application's `Server: BaseHTTP`
and `Date` headers. To exercise state changes, send
`{"username":"alice","password":"local-test-password"}` to `POST /login` as JSON.
Use the returned cookie for `PUT /state` with a JSON `value`, then read it back
with `GET /state`. `POST /logout` revokes the cookie. Restarting the application
resets its in-memory state. [Reference application](reference_app.py)

## Lua interface and forwarding

```lua
local profile = dofile("camouflage/lua/dionaea_sip.lua")
local sip = profile.decide("OPTIONS sip:nm SIP/2.0\r\n")    -- sip.action == "reply"
local http = profile.decide("OPTIONS /state HTTP/1.1\r\n") -- http.action == "pass"
```

A `reply` result carries the wire bytes in `response`. The accepted first line
has uppercase `OPTIONS`, a printable nonempty `sip:` or `sips:` address,
`SIP/2.0`, single spaces between fields and a final CRLF. For `pass`, the
adapter forwards the buffered prefix and relays the rest of the TCP stream in
both directions. HTTP request bodies, later requests on a keep-alive connection,
and CORS preflights reach the backend. Use `--mode passthrough` to disable the
profile on the same transport. [Lua profile](lua/dionaea_sip.lua) · [Lua driver](lua/decide.lua) · [TCP adapter](adapter.py)

The adapter inspects up to 8 KiB for up to 10 seconds. An incomplete or oversized
prefix is passed to the backend. A Lua failure or 1-second policy timeout also
forwards the request and increments `policy_errors`. The defaults allow 32 active
connections, 64 KiB of buffering per direction, 3 seconds to connect to the
backend and 30 seconds of relay idle time. The reference application supports
plaintext HTTP/1.0 and HTTP/1.1 with Content-Length request bodies and chunked
response streaming. [Profile tests](tests/test_profile.lua)

## Reproduce the comparison

Stop both demo processes with Ctrl-C to free port 8081. Use a Linux checkout
whose path has no spaces, with Bash, Git, Python 3.9+, GCC, G++, make, tar and
the standard build utilities available. The setup builds the checkout's Nmap
and Lua. The comparison prints the path to its fresh `summary.json`.

```sh
bash tools/codex-cloud/setup.sh --jobs 4
python3 -B tools/codex-cloud/test_http_camouflage.py
```

For each presentation the harness compares a direct connection, pass-through,
active camouflage, and a restored direct connection on the same port.
It checks HTTP before and after each ordinary Nmap service scan. On the
reference application, authentication, state writes, logout, OPTIONS/CORS,
pipelining, and streamed responses passed in all 12 cases.

| Application's `--presentation` | HTTP `Server` header | Nmap product with the profile active |
| --- | --- | --- |
| `generic` | Absent | `Dionaea Honeypot httpd` |
| `basehttp` | `BaseHTTP` | `Dionaea Honeypot httpd` |
| `basehttp-versioned` | BaseHTTP and Python version numbers | `BaseHTTPServer` |

The versioned header identifies the application before Nmap tries the SIP
request. This is the expected negative control. In the earlier published record,
`basehttp` refers to the versioned presentation now called `basehttp-versioned`.
Each case saves its scan output alongside the application
checks. [Comparison harness](../tools/codex-cloud/test_http_camouflage.py) · [Archived measurements](../review/codex-cloud/http-camouflage-20261122/README.md) · [Project roadmap](../docs/honeypot-camouflage-roadmap.md)

The reference runtime and profile tests use the [BSD-2-Clause license](LICENSE).
