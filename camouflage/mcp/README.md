# Read-only Service Camouflage MCP

[日本語](README-ja.md)

On Debian 13 amd64, check whether a scheduled job’s local `ssh-managed` client still matches a tested build. The same program provides read-only MCP tools over standard input and output. It opens no network port, runs no external command and changes no SSH settings.

## Check the job runner after a Debian update

**Version 0.2.0 in this source tree** recognizes Managed OpenSSH 1.1.0 and 1.1.1. The [older 0.1.0 package](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.1.0) recognizes only the 1.1.0 server and has no client check. To build 0.2.0 from `camouflage/mcp`, use Go 1.23 or newer, Bash and `dpkg-deb` on Linux. The Go module uses only the standard library.

```sh
go test -buildvcs=false ./...
bash package.sh ./dist
sudo apt install --no-remove ./dist/service-camouflage-mcp_0.2.0-1_amd64.deb
```

Run this command **on the job runner**, as the ordinary account that normally runs the job. It needs no MCP client. It prints one JSON object with the local versions, prediction and reason.

```sh
/usr/bin/service-camouflage-mcp --check-ssh-client
```

| Exit | Prediction | Action |
| --- | --- | --- |
| 0 | `managed_eligible` | Local files and versions match. Verify a fresh connection and the next job’s output. |
| 1 | `would_stop` | The recognized client would refuse to connect. Check `selector_reason` for a Debian version change or digest mismatch. Keep security updates installed. |
| 2 | `unknown` | Check installation, permissions and pending package updates. Retry after dpkg finishes. Invocation or privilege errors also return 2 with a diagnostic on stderr. |

Have the scheduler alert on any nonzero exit. The check runs once and cannot confirm connectivity, credentials or a completed backup. Keep monitoring the actual job and its destination. Never retry a managed job automatically with the stock client. [Recovery and missed runs](../native/managed-openssh/README.md#apply-future-debian-updates)

## Connect an MCP client

Register the following stdio server in your MCP client. Launch the client as an ordinary user. The MCP binary refuses root, set-ID credentials and privileged process capabilities. The package installs no daemon, sudo rule or SSH configuration.

```json
{
  "mcpServers": {
    "service-camouflage": {
      "command": "/usr/bin/service-camouflage-mcp",
      "args": []
    }
  }
}
```

For example, ask **“Which SSH worker was observed, and what did the release tests establish about the session guard?”** Both tools take exactly one argument, such as `{"service":"ssh"}`. Valid service names are `http`, `https`, `ssh` and `ftp`.

| Tool | How to read its answer |
| --- | --- |
| `get_service_status` | For SSH, `local_client` gives the same result as the command above. `observed_sessions` reports a recent worker sample. `next_session` predicts server behavior **if the listener uses that selector**. Other services report `unknown` for local mode. |
| `get_verification_results` | Returns the tested version, UTC date, observations, sources and record age. After 30 days the bundled record is marked `stale`. An exact match of installed SSH server files does not verify the clients or protection on a particular connection. `current_host_protections` remains `unverified`. |

After an update the server may report `stock_fallback` while the local client reports `would_stop`. The server will try Debian’s stock worker. This does not guarantee that it starts. A host without the client package reports `managed_client_package_absent` even if the server is eligible. For SSH, historical results follow the installed server release when recognized. Otherwise the tool shows the latest bundled record with an unverified build match.

## Observe existing SSH workers (optional)

An administrator can publish a short-lived observation of **one enrolled dedicated listener**. The sampler checks that the supplied PID belongs to the installed Debian listener and that its dedicated configuration is listed in `/etc/service-camouflage/managed-sshd-listeners`. It inspects child process metadata and matches worker executable inodes. It does not log in, access keys or change the listener. Installing the package leaves the sampler unscheduled.

Choose an existing, dedicated local group whose members may see worker counts. Grant the account running the MCP client membership through your usual account management. As the administrator, prepare the runtime directory after boot using that group. The setgid bit lets new records inherit the reader group. Replace the sample group name and PID below with your values.

```sh
sudo install -d -o root -g service-mcp-readers -m 2750 /run/service-camouflage-mcp
listener_pid=12345
sudo /bin/bash /usr/share/service-camouflage-mcp/examples/observe-ssh "$listener_pid"
```

The sampler atomically publishes counts in the root-owned `/run/service-camouflage-mcp/ssh.json` (mode 0640). A later sample replaces the previous one. The MCP reader accepts a sample up to 60 seconds old from the same boot and listener PID/start time. Managed workers, stock workers and a mixture are reported separately. An idle listener, an unresolved child, an expired sample or insufficient permissions gives `unknown` with a reason. The counts describe workers on `listener_pid` at `observed_at`. They do not count authenticated users or prove how a future connection will be handled.
