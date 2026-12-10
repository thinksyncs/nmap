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
}

func sshRecord(name, version, status string) string {
	return fmt.Sprintf("Package: %s\nStatus: %s\nArchitecture: amd64\nVersion: %s\n", name, status, version)
}

func newInstallation(t *testing.T) (systemFiles, []binaryReceipt) {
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
	var receipts []binaryReceipt
	for _, item := range reviewedServer {
		localFile(t, fs, item.path, item.path, 0755)
		sum := sha256.Sum256([]byte(item.path))
		receipts = append(receipts, binaryReceipt{item.path, fmt.Sprintf("%x", sum)})
	}
	return fs, receipts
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
			localFile(t, fs, qualifiedPath, "other", 0755)
		}},
		{"unrecognized selector", "unknown", "unrecognized_selector", func(t *testing.T, fs systemFiles) {
			localFile(t, fs, selectorPath, "other", 0755)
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
			if err := os.Chmod(filepath.Join(fs.root, qualifiedPath), 0777); err != nil {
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
			got := inspectPackages(fs, receipts)
			if got.Prediction != tc.prediction || got.Reason != tc.reason {
				t.Fatalf("got %+v, want %s %s", got, tc.prediction, tc.reason)
			}
		})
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
