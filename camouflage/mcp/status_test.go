// SPDX-License-Identifier: BSD-2-Clause
//go:build linux

package main

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func localFile(t *testing.T, fs systemFiles, path, contents string, mode os.FileMode) {
	t.Helper()
	dest := filepath.Join(fs.root, path)
	if err := os.MkdirAll(filepath.Dir(dest), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dest, []byte(contents), mode); err != nil {
		t.Fatal(err)
	}
	// Model package modes even when the build user's umask is 077.
	if err := os.Chmod(dest, mode); err != nil {
		t.Fatal(err)
	}
}

func sshRecord(name, version, status string) string {
	return fmt.Sprintf("Package: %s\nStatus: %s\nArchitecture: amd64\nVersion: %s\n", name, status, version)
}

func newInstallation(t *testing.T) (systemFiles, selectorPolicy) {
	t.Helper()
	fs := systemFiles{root: t.TempDir(), owner: uint32(os.Geteuid())}
	if err := os.MkdirAll(filepath.Join(fs.root, updatesPath), 0755); err != nil {
		t.Fatal(err)
	}
	localFile(t, fs, "usr/lib/os-release", "ID=debian\nVERSION_ID=\"13\"\n", 0644)
	// Held packages still run an installed version. Unrelated foreign-arch
	// stanzas and folded fields must not override the native record.
	data := sshRecord("openssh-server", reviewedOpenSSH, "hold ok installed") + "\n" +
		strings.Replace(sshRecord("openssh-server", "2.0", "install ok unpacked"), "amd64", "i386", 1) + "\n" +
		sshRecord("service-camouflage-openssh-server", managedVersion, "install ok installed") +
		"Description: example\n Version: 4.0\n"
	localFile(t, fs, statusPath, data, 0644)
	return fs, installFixture(t, fs, reviewedServer, managedVersion)
}

// Give each test release distinct bytes. Never edit the production digests.
func installFixture(t *testing.T, fs systemFiles, policy selectorPolicy, version string) selectorPolicy {
	t.Helper()
	digest := func(data string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(data))) }
	policy.stock = append([]binaryReceipt(nil), policy.stock...)
	for i, item := range policy.stock {
		localFile(t, fs, item.path, item.path, 0755)
		policy.stock[i].digest = digest(item.path)
	}
	selector := managedDir + policy.program
	payload := managedDir + "qualified/" + policy.program
	localFile(t, fs, selector, selector+version, 0755)
	localFile(t, fs, payload, payload+version, 0755)
	if policy.role == "client" {
		if err := os.Symlink("../lib/service-camouflage/openssh/ssh-managed", filepath.Join(fs.root, "usr/bin/ssh-managed")); err != nil {
			t.Fatal(err)
		}
	}
	releases := make(map[string]managedDigests)
	for v := range policy.releases {
		releases[v] = managedDigests{digest(selector + v), digest(payload + v)}
	}
	policy.releases = releases
	return policy
}

func TestSSHQualification(t *testing.T) {
	cases := []struct {
		name, prediction, reason string
		change                   func(*testing.T, systemFiles)
	}{
		{"matches published set", "managed_eligible", "release_files_match", nil},
		{"unreviewed stock revision", "stock_fallback", "openssh_version_not_qualified", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, statusPath, sshRecord("openssh-server", "1:10.6p2", "install ok installed")+"\n"+
				sshRecord("service-camouflage-openssh-server", managedVersion, "install ok installed"), 0644)
		}},
		{"unreviewed vendor executable", "stock_fallback", "qualified_digest_mismatch", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, "usr/sbin/sshd", "other", 0755)
		}},
		{"unreviewed worker", "stock_fallback", "qualified_digest_mismatch", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, managedDir+"qualified/sshd-session-managed", "other", 0755)
		}},
		{"unrecognized selector", "unknown", "unrecognized_selector", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, managedDir+"sshd-session-managed", "other", 0755)
		}},
		{"stock package absent", "unknown", "openssh_server_package_not_configured", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, statusPath, sshRecord("service-camouflage-openssh-server", managedVersion, "install ok installed"), 0644)
		}},
		{"managed package absent", "unknown", "managed_server_package_absent", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, statusPath, sshRecord("openssh-server", reviewedOpenSSH, "install ok installed"), 0644)
		}},
		{"interrupted package", "unknown", "openssh_server_package_not_configured", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, statusPath, sshRecord("openssh-server", reviewedOpenSSH, "install reinstreq half-installed")+"\n"+
				sshRecord("service-camouflage-openssh-server", managedVersion, "install ok installed"), 0644)
		}},
		{"pending dpkg journal", "unknown", "dpkg_journal_pending_or_unreadable", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, updatesPath+"/0004", "", 0644)
		}},
		{"duplicate target stanza", "unknown", "dpkg_metadata_unverified", func(t *testing.T, fs systemFiles) {
			data := sshRecord("openssh-server", reviewedOpenSSH, "install ok installed")
			localFile(t, fs, statusPath, data+"\n"+data, 0644)
		}},
		{"host is not approved distribution", "unknown", "unsupported_or_unverified_distribution", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, "usr/lib/os-release", "ID=debian\nVERSION_ID=14\n", 0644)
		}},
		{"untrusted write permissions", "unknown", "system_binary_unverified", func(t *testing.T, fs systemFiles) {
			if err := os.Chmod(filepath.Join(fs.root, managedDir, "qualified/sshd-session-managed"), 0777); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fs, receipts := newInstallation(t)
			if tc.change != nil {
				tc.change(t, fs)
			}
			got := inspectPackages(fs, receipts)["server"]
			if got.Prediction != tc.prediction || got.Reason != tc.reason {
				t.Fatalf("got %+v, want %s %s", got, tc.prediction, tc.reason)
			}
		})
	}
}

func TestLocalClientAfterUpdate(t *testing.T) {
	fs, server := newInstallation(t)
	client := installFixture(t, fs, reviewedClient, managedVersion)
	writeStatus := func(serverVersion, clientVersion string) {
		t.Helper()
		data := []string{
			sshRecord("openssh-server", serverVersion, "install ok installed"),
			sshRecord("service-camouflage-openssh-server", managedVersion, "install ok installed"),
			sshRecord("openssh-client", clientVersion, "hold ok installed"),
			sshRecord("service-camouflage-openssh-client", managedVersion, "install ok installed"),
		}
		localFile(t, fs, statusPath, strings.Join(data, "\n"), 0644)
	}
	check := func(wantServer, wantClient, reason string) {
		t.Helper()
		got := inspectPackages(fs, server, client)
		if got["server"].Prediction != wantServer || got["client"].Prediction != wantClient || got["client"].Reason != reason {
			t.Fatalf("unexpected package predictions: %+v", got)
		}
	}
	const newer = "1:10.6p2-1~bpo13+1"
	check("managed_eligible", "unknown", "managed_client_package_absent")
	writeStatus(reviewedOpenSSH, reviewedOpenSSH)
	check("managed_eligible", "managed_eligible", "release_files_match")
	writeStatus(newer, reviewedOpenSSH)
	check("stock_fallback", "managed_eligible", "release_files_match")
	writeStatus(reviewedOpenSSH, newer)
	check("managed_eligible", "would_stop", "openssh_version_not_qualified")
	writeStatus(newer, newer)
	check("stock_fallback", "would_stop", "openssh_version_not_qualified")
	writeStatus(reviewedOpenSSH, reviewedOpenSSH)
	check("managed_eligible", "managed_eligible", "release_files_match")
	localFile(t, fs, "usr/bin/sftp", "changed", 0755)
	check("managed_eligible", "would_stop", "qualified_digest_mismatch")
	localFile(t, fs, updatesPath+"/0001", "pending", 0644)
	check("unknown", "unknown", "dpkg_journal_pending_or_unreadable")
}

func TestReleaseBinding(t *testing.T) {
	for _, policy := range []selectorPolicy{reviewedClient, reviewedServer} {
		for _, version := range []string{previousManagedVersion, managedVersion} {
			t.Run(policy.role+"/"+version, func(t *testing.T) {
				fs, _ := newInstallation(t)
				p := installFixture(t, fs, policy, version)
				setVersion := func(v string) {
					localFile(t, fs, statusPath, sshRecord("openssh-"+p.role, reviewedOpenSSH, "install ok installed")+"\n"+
						sshRecord("service-camouflage-openssh-"+p.role, v, "install ok installed"), 0644)
				}
				check := func(prediction, reason string) {
					t.Helper()
					got := inspectPackages(fs, p)[p.role]
					if got.Prediction != prediction || got.Reason != reason {
						t.Fatalf("got %+v, want %s %s", got, prediction, reason)
					}
				}
				other := previousManagedVersion
				if version == previousManagedVersion {
					other = managedVersion
				}
				setVersion(version)
				check("managed_eligible", "release_files_match")
				setVersion("1.2.3-1")
				check("unknown", "managed_"+p.role+"_package_not_reviewed")
				setVersion(other)
				check("unknown", "unrecognized_selector")
				setVersion(version)
				path := managedDir + "qualified/" + p.program
				localFile(t, fs, path, path+other, 0755)
				check(p.onMismatch, "qualified_digest_mismatch")
			})
		}
	}
}

func TestClientCommandMustBePackagedLink(t *testing.T) {
	fs, _ := newInstallation(t)
	client := installFixture(t, fs, reviewedClient, managedVersion)
	localFile(t, fs, statusPath, sshRecord("openssh-client", reviewedOpenSSH, "install ok installed")+"\n"+
		sshRecord("service-camouflage-openssh-client", managedVersion, "install ok installed"), 0644)
	path := filepath.Join(fs.root, "usr/bin/ssh-managed")
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	for _, target := range []string{"", "ssh"} {
		if target != "" {
			if err := os.Symlink(target, path); err != nil {
				t.Fatal(err)
			}
		}
		got := inspectPackages(fs, client)["client"]
		if got.Prediction != "unknown" || got.Reason != "client_command_unverified" {
			t.Fatalf("missing or redirected public client reported as %+v", got)
		}
	}
}

func TestTrustedPathAndReplacement(t *testing.T) {
	fs, _ := newInstallation(t)
	path := filepath.Join(fs.root, "usr/sbin")
	if err := os.Rename(path, path+"-real"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(path+"-real", path); err != nil {
		t.Fatal(err)
	}
	if f, err := fs.open("usr/sbin/sshd", false); err == nil {
		f.Close()
		t.Fatal("followed intermediate symlink")
	}
	fifo := filepath.Join(fs.root, "fifo")
	if err := syscall.Mkfifo(fifo, 0644); err != nil {
		t.Fatal(err)
	}
	if f, err := fs.open("fifo", false); err == nil {
		f.Close()
		t.Fatal("opened a FIFO as a data file")
	}
	if err := os.Symlink(filepath.Join(fs.root, statusPath), filepath.Join(fs.root, "alias")); err != nil {
		t.Fatal(err)
	}
	if f, err := fs.open("alias", false); err == nil {
		f.Close()
		t.Fatal("followed final symlink")
	}
	s := statusSnapshot{fs, make(map[string]fileStamp)}
	if !s.cleanJournal() {
		t.Fatal("expected empty journal")
	}
	f, _, err := s.open(statusPath, false)
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	before := filepath.Join(fs.root, statusPath)
	if err := os.Rename(before, before+"-old"); err != nil {
		t.Fatal(err)
	}
	localFile(t, fs, statusPath, "replacement", 0644)
	if s.stable() {
		t.Fatal("a replaced status file must invalidate the result")
	}
}
