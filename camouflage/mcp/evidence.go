// SPDX-License-Identifier: BSD-2-Clause
package main

import "time"

// This reporting window never enables a profile or authorizes an operation.
const evidenceMaxAgeDays = 30
const projectURL = "https://github.com/thinksyncs/nmap"
const managedRelease = projectURL + "/releases/download/managed-openssh-v"

type evidenceSource struct {
	URL    string `json:"url"`
	SHA256 string `json:"sha256,omitempty"`
}

type testRecord struct {
	TestedAt     string            `json:"tested_at"`
	Scope        string            `json:"test_scope"`
	Versions     map[string]string `json:"tested_versions"`
	Observations []string          `json:"observations"`
	Sources      []evidenceSource  `json:"sources"`
}

// Both archives contain these observations. Keep the actual test versions
// fixed below even if the local qualification policy changes in a later build.
var sshObservations = []string{
	"The enrolled client authenticated using a public key, executed a command and transferred 65,536 bytes over SFTP.",
	"The server rejected an incorrect client key and the client rejected a mismatched pinned host key.",
	"The logs recorded no-more-sessions sent and received on single-use command and idle connections. An explicitly multiplexed connection permitted additional sessions.",
	"Nmap reported OpenSSH on baseline and rollback, and SSHTroll ssh honeypot with the managed worker.",
	"After the tested upgrade to Debian 1:10.6p2-1~bpo13+1 an existing connection survived. New SSH and SFTP sessions used the stock client and worker. The managed client refused to connect.",
}

var previousSSHRecord = testRecord{
	TestedAt:     "2026-12-07T14:46:59Z",
	Scope:        "Debian 13 amd64 dedicated loopback listener and enrolled managed client",
	Versions:     map[string]string{"managed_packages": "1.1.0-1", "debian_openssh": "1:10.0p1-7+deb13u4", "nmap": "7.992SVN", "source_revision": "c9544259765e71df1275a80285ec184aa5590201"},
	Observations: sshObservations,
	Sources: []evidenceSource{
		{URL: projectURL + "/actions/runs/47845266777/attempts/1"},
		{managedRelease + "1.1.0/managed-openssh-evidence-1.1.0.zip", "f32fe33dd9627facc9c1f1b44d300a4e79eab5b6839baff5f4218ef4baa9458e"},
		{managedRelease + "1.1.0/installed-upgrade.log", "02d0a6fe3f20cd6e880c7b1688d7201248d7f8c3649c2ae013d8bbe46a02d443"},
	},
}

// Records are bundled with the program. MCP arguments cannot select a URL or
// file to load. Digests on downloadable files refer to those exact bytes.
var testRecords = map[string]testRecord{
	"http": {
		TestedAt: "2026-11-21T16:27:20Z",
		Scope:    "Linux x86_64 reference HTTP adapter and application on loopback",
		Versions: map[string]string{"lua": "5.4.9", "python": "3.12.14", "nmap": "7.992SVN", "adapter_sha256": "7d1e32ffabe1bbedd36dab03a698cc7e1b9972b5e28a4b0296bf81326b50ff45"},
		Observations: []string{
			"The generic presentation received the Dionaea Honeypot httpd label only while the profile was active.",
			"Authentication, application state changes and logout were checked before and after the scans.",
			"The fully versioned HTTP header identified BaseHTTPServer in all four phases.",
		},
		Sources: []evidenceSource{{"https://raw.githubusercontent.com/thinksyncs/nmap/40c7c45cce86f9c723e0d2c176ef2603fb0baa91/review/codex-cloud/http-camouflage-20261122/validation.json", "f76feb0bfc6db64d27dfe8f167c1e3c6d7a29f13bad853848107a895eeccf6b2"}},
	},
	"https": {
		TestedAt: "2026-12-06T15:04:15Z",
		Scope:    "Windows Server 2022 x64 loopback demo with Nginx TLS termination",
		Versions: map[string]string{"nginx": "1.31.10", "nmap": "7.993", "fixture_revision": "4d5c307afa414c2f9ebeef18612bde2ee89cc55a"},
		Observations: []string{
			"A 4,096-byte HTTPS response was verified before and after each inventory. Certificate hostname mismatch was rejected.",
			"Nmap recorded ssl/unknown, ssl/Dionaea Honeypot httpd, and ssl/unknown across baseline, active and restored phases.",
		},
		Sources: []evidenceSource{{URL: projectURL + "/actions/runs/47664337450/attempts/1"}, {URL: projectURL + "/actions/runs/47664864862/attempts/1"}},
	},
	"ssh": {
		TestedAt:     "2026-12-28T15:27:13Z",
		Scope:        "Debian 13 amd64 dedicated loopback listener and enrolled managed client, including migration from 1.0.0 through 1.1.0 to 1.1.1",
		Versions:     map[string]string{"managed_packages": "1.1.1-1", "debian_openssh": "1:10.0p1-7+deb13u4", "nmap": "7.992SVN", "source_revision": "717d1545f84a7473db5855a3bcf42912056d9fb9"},
		Observations: sshObservations,
		Sources: []evidenceSource{
			{URL: projectURL + "/actions/runs/52324371868/attempts/2"},
			{managedRelease + "1.1.1/managed-openssh-evidence-1.1.1.zip", "9d85a8f5f98f563ab0875f5011016d43f073ca1ad580a520b7e2e12c7e4294de"},
			{managedRelease + "1.1.1/installed-upgrade.log", "69288f3ebc97444948311221ff72caea77018fefdbbedf65d331e4fbbe4ee326"},
		},
	},
	"ftp": {
		TestedAt: "2026-12-06T15:13:54Z",
		Scope:    "Windows Server 2022 x64 loopback ProFTPD fixture under Cygwin",
		Versions: map[string]string{"proftpd": "1.3.9f", "nmap": "7.993", "fixture_revision": "2e29d001ef81ab5abe808058d4ce0353e10b8987"},
		Observations: []string{
			"The server rejected the wrong password, an authenticated client stored and retrieved 65,536 bytes, and an established control connection survived each tested phase.",
			"Nmap reported ProFTPD, Dionaea honeypot ftpd, Nepenthes HoneyTrap fake vulnerable ftpd, then ProFTPD on restoration.",
		},
		Sources: []evidenceSource{{URL: projectURL + "/actions/runs/47665191292/attempts/1"}},
	},
}

type evidenceReport struct {
	Service         string      `json:"service"`
	Freshness       string      `json:"record_freshness"`
	MaxAgeDays      int         `json:"record_max_age_days"`
	AgeDays         *int        `json:"record_age_days,omitempty"`
	BuildBinding    string      `json:"installed_server_build"`
	HostProtections string      `json:"current_host_protections"`
	Record          *testRecord `json:"historical_test,omitempty"`
}

func verificationResults(service string) any {
	var server sshQualification
	if service == "ssh" {
		server = sshFileEligibility()
	}
	return reportFromRecord(service, historicalRecord(service, server.ManagedVersion), time.Now(), server)
}

func historicalRecord(service, installedVersion string) testRecord {
	if service == "ssh" && installedVersion == previousSSHRecord.Versions["managed_packages"] {
		return previousSSHRecord
	}
	return testRecords[service]
}

func reportFromRecord(service string, record testRecord, now time.Time, server sshQualification) evidenceReport {
	report := evidenceReport{
		Service: service, MaxAgeDays: evidenceMaxAgeDays, Freshness: "unverified",
		BuildBinding: "unverified", HostProtections: "unverified",
	}
	checked, err := time.Parse(time.RFC3339, record.TestedAt)
	if err != nil || checked.After(now) || record.Scope == "" || len(record.Observations) == 0 || len(record.Versions) == 0 || len(record.Sources) == 0 {
		return report
	}
	age := now.Sub(checked)
	days := int(age / (24 * time.Hour))
	report.AgeDays = &days
	report.Record = &record
	report.Freshness = "within_window"
	if age > evidenceMaxAgeDays*24*time.Hour {
		report.Freshness = "stale"
	}
	// Even an exact match of the installed server build says nothing about
	// which process serves a connection or how a remote client is configured.
	if service == "ssh" && server.ManagedVersion != "" && server.ManagedVersion == record.Versions["managed_packages"] {
		switch server.Prediction {
		case "managed_eligible":
			if server.OpenSSHVersion != "" && server.OpenSSHVersion == record.Versions["debian_openssh"] {
				report.BuildBinding = "matches_tested_server_files"
			}
		case "stock_fallback":
			report.BuildBinding = "outside_managed_qualification"
		}
	}
	return report
}
