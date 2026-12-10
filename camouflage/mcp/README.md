# Read-only Service Camouflage MCP

[日本語](README-ja.md)

Ask a local MCP client which SSH worker was observed, which worker the installed selector is expected to start, and what the project tested for HTTP, HTTPS, SSH and FTP. The server uses standard input and output on Debian 13 amd64. It opens no network port, runs no external command and has no operation for switching a profile.

## Install and connect

Download the Debian package and `SHA256SUMS` to one directory from the [0.1.0 release](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.1.0). Verify the checksum, then install the package.

```sh
sha256sum -c SHA256SUMS
sudo apt install --no-remove ./service-camouflage-mcp_0.1.0-1_amd64.deb
```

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
| `get_service_status` | For SSH, `observed_sessions` reports the most recent eligible local sample. `next_session` predicts how the published 1.1.0 selector would behave **if the listener uses it**. Other services report `unknown` for the local mode in this release. |
| `get_verification_results` | Returns the tested version, UTC date, observations, sources and record age. After 30 days the bundled record is marked `stale`. An exact match of installed SSH server files does not verify the clients or protection on a particular connection. `current_host_protections` remains `unverified`. |

For example, `selector_prediction: stock_fallback` with `openssh_version_not_qualified` means the installed selector would choose Debian's stock worker because the distribution version changed. `managed_eligible` means the expected selector and executable digests match. A pending dpkg transaction, unreadable metadata or an unfamiliar selector returns `unknown`. These queries neither connect to the listener nor change how Debian updates it. [Managed OpenSSH update behavior](https://github.com/thinksyncs/nmap/blob/managed-openssh-v1.1.0/camouflage/native/managed-openssh/README.md)

## Observe existing SSH workers (optional)

An administrator can publish a short-lived observation of **one enrolled dedicated listener**. The sampler checks that the supplied PID belongs to the installed Debian listener and that its dedicated configuration is listed in `/etc/service-camouflage/managed-sshd-listeners`. It inspects child process metadata and matches worker executable inodes. It does not log in, access keys or change the listener. Installing the package leaves the sampler unscheduled.

Choose an existing, dedicated local group whose members may see worker counts. Grant the account running the MCP client membership through your usual account management. As the administrator, prepare the runtime directory after boot using that group. The setgid bit lets new records inherit the reader group. Replace the sample group name and PID below with your values.

```sh
sudo install -d -o root -g service-mcp-readers -m 2750 /run/service-camouflage-mcp
listener_pid=12345
sudo /bin/bash /usr/share/service-camouflage-mcp/examples/observe-ssh "$listener_pid"
```

The sampler atomically publishes counts in the root-owned `/run/service-camouflage-mcp/ssh.json` (mode 0640). A later sample replaces the previous one. The MCP reader accepts a sample up to 60 seconds old from the same boot and listener PID/start time. Managed workers, stock workers and a mixture are reported separately. An idle listener, an unresolved child, an expired sample or insufficient permissions gives `unknown` with a reason. The counts describe workers on `listener_pid` at `observed_at`. They do not count authenticated users or prove how a future connection will be handled.

## Build

With Go 1.23 or newer, Bash and `dpkg-deb` on Linux, run the following in `camouflage/mcp`. The Go module uses the standard library.

```sh
go test -buildvcs=false ./...
bash package.sh ./dist
```
