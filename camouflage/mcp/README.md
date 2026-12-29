# Read-only Service Camouflage MCP

[日本語](README-ja.md)

Check whether a scheduled job’s local `ssh-managed` client still matches a tested build. **Service Camouflage MCP 0.2.0** recognizes Managed OpenSSH 1.1.0 and 1.1.1 on Debian 13 amd64. The check runs locally without a network connection, an MCP client or changes to SSH.

## Install or upgrade to 0.2.0

Install this package on the **machine that runs the job**. It installs the checker, leaving your OpenSSH packages and services unchanged. If you administer a single remote server, keep your usual management login available. Test on a noncritical job before adding a check that can stop a backup.

1. Save all four files from the [0.2.0 release](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.2.0) in one folder. Download the [Debian package](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/service-camouflage-mcp_0.2.0-1_amd64.deb), [SHA256SUMS](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/SHA256SUMS), [verification.txt](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/verification.txt) and [provenance.jsonl](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/provenance.jsonl).
2. Open that folder in a terminal. Use a current [GitHub CLI](https://cli.github.com/) to verify the signed provenance of the package and checksum list, then verify the checksums. Installation proceeds only if every check passes.

```sh
deb=service-camouflage-mcp_0.2.0-1_amd64.deb
gh attestation verify "./$deb" --bundle provenance.jsonl --repo thinksyncs/nmap \
  --signer-workflow thinksyncs/nmap/.github/workflows/service-mcp.yml \
  --source-ref refs/tags/service-mcp-v0.2.0 &&
gh attestation verify SHA256SUMS --bundle provenance.jsonl --repo thinksyncs/nmap \
  --signer-workflow thinksyncs/nmap/.github/workflows/service-mcp.yml \
  --source-ref refs/tags/service-mcp-v0.2.0 &&
sha256sum -c SHA256SUMS &&
sudo apt install --no-remove "./$deb"
```

## Check the job runner after a Debian update

Run this once after installation and after each update, as the job’s ordinary user **without sudo**. The JSON output includes the prediction, reason and any local versions found.

```sh
/usr/bin/service-camouflage-mcp --check-ssh-client
```

| Exit | Prediction | Action |
| --- | --- | --- |
| 0 | `managed_eligible` | Local files and versions match. Verify a fresh connection and the next job’s output. |
| 1 | `would_stop` | The recognized client would refuse to connect. Check `selector_reason` for a Debian version change or digest mismatch. Keep security updates installed. |
| 2 | `unknown` | Check installation, permissions and pending package updates. Retry after dpkg finishes. Invocation or privilege errors also return 2 with a diagnostic on stderr. |

If `managed_client_package_absent` appears on a server that only receives connections, run the check on the sending machine. The [older MCP 0.1.0](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.1.0) recognizes only the 1.1.0 server and has no client check.

**If a job stops**, alert on the nonzero exit and record the last successful transfer. Never retry automatically with the stock client. Resolve the reported cause or wait for a client qualified for the updated Debian version. Once the check returns 0, test a new login and SFTP transfer. Compare the destination with the job log, replay only missing runs and verify the next scheduled output. The check itself never connects or sends alerts. [Recovery and missed runs](../native/managed-openssh/README.md#apply-future-debian-updates)

## Connect an MCP client

Save a copy of your MCP configuration. If it already has an `mcpServers` object, add only the `service-camouflage` entry inside it. Restart your MCP client as an ordinary user. The binary refuses root, set-ID credentials and privileged capabilities. The package installs no daemon or sudo rule.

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

After an update the server may report `stock_fallback` while the local client reports `would_stop`. The server will try Debian’s stock worker. This does not guarantee that it starts. SSH results follow the installed server release when recognized. Otherwise the latest bundled record appears with an unverified build match.

## Remove the checker and restore the job

1. If you added a systemd `ExecStartPre` check, restore the saved service configuration or remove only that check. Run `sudo systemctl daemon-reload` for a system service. Undo any scheduler or sampler entries you added. Keep jobs paused if their client is still unqualified.
2. Restore the saved MCP configuration or remove just the `service-camouflage` entry. Restart the MCP client.
3. Preview `apt-get -s remove service-camouflage-mcp`. If only the expected package is listed, run `sudo apt remove service-camouflage-mcp`. Confirm a new management login and check the next job’s output when it is safe to resume.

For help, leave a [public comment on the support commit](https://github.com/thinksyncs/nmap/commit/0f945cadd2b5ee9792a096f2b3b297a5abc035d3#comments). Include the package versions, exit code and `selector_reason`. Omit hostnames, keys, credentials and raw configuration.

## Build from source (optional)

In `camouflage/mcp`, use Go 1.23 or newer, Bash and `dpkg-deb` on Linux. The Go module uses only the standard library. Release attestations cover the published artifact. A local build may differ.

```sh
go test -buildvcs=false ./... &&
bash package.sh ./dist &&
sudo apt install --no-remove ./dist/service-camouflage-mcp_0.2.0-1_amd64.deb
```

## Observe existing SSH workers (optional)

An administrator can publish a short-lived observation of **one enrolled dedicated listener**. The sampler checks that the supplied PID belongs to the installed Debian listener and that its dedicated configuration is listed in `/etc/service-camouflage/managed-sshd-listeners`. It inspects child process metadata and matches worker executable inodes. It does not log in, access keys or change the listener. Installing the package leaves the sampler unscheduled.

Choose an existing, dedicated local group whose members may see worker counts. Grant the account running the MCP client membership through your usual account management. As the administrator, prepare the runtime directory after boot using that group. The setgid bit lets new records inherit the reader group. Replace the sample group name and PID below with your values.

```sh
sudo install -d -o root -g service-mcp-readers -m 2750 /run/service-camouflage-mcp
listener_pid=12345
sudo /bin/bash /usr/share/service-camouflage-mcp/examples/observe-ssh "$listener_pid"
```

The sampler atomically publishes counts in the root-owned `/run/service-camouflage-mcp/ssh.json` (mode 0640). A later sample replaces the previous one. The MCP reader accepts a sample up to 60 seconds old from the same boot and listener PID/start time. Managed workers, stock workers and a mixture are reported separately. An idle listener, an unresolved child, an expired sample or insufficient permissions gives `unknown` with a reason. The counts describe workers on `listener_pid` at `observed_at`. They do not count authenticated users or prove how a future connection will be handled.
