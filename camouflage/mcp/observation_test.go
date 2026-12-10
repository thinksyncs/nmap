// SPDX-License-Identifier: BSD-2-Clause
//go:build linux

package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestWorkerObservationScope(t *testing.T) {
	root := t.TempDir()
	fs := systemFiles{root: root, owner: uint32(os.Getuid())}
	put := func(name string, data []byte) {
		t.Helper()
		file := filepath.Join(root, name)
		if err := os.MkdirAll(filepath.Dir(file), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	now := time.Unix(1000, 0)
	s := sample{Schema: 1, Boot: "b9f3dcfb-38d4-40e5-b4bf-0543ee51f436", Timestamp: now.Unix(), PID: 234, Start: 1901, Managed: 1}
	stat := func(start int) []byte {
		return []byte("234 (sshd) S " + strings.Repeat("0 ", 18) + strconv.Itoa(start) + " 0\n")
	}
	put("proc/sys/kernel/random/boot_id", []byte(s.Boot+"\n"))
	put("proc/234/stat", stat(1901))
	record := func(s sample) {
		t.Helper()
		b, err := json.Marshal(s)
		if err != nil {
			t.Fatal(err)
		}
		put(observationPath, b)
	}
	check := func(at time.Time, mode, reason string) {
		t.Helper()
		o := readWorkerObservation(fs, systemFiles{root: filepath.Join(root, "proc"), owner: fs.owner}, at)
		if o.Mode != mode || o.Reason != reason {
			t.Fatalf("got %+v, want %s / %s", o, mode, reason)
		}
	}
	check(now, "unknown", "no_operator_sample")
	record(s)
	check(now, "managed", "sampled_worker_executables")
	got := readWorkerObservation(fs, systemFiles{root: filepath.Join(root, "proc"), owner: fs.owner}, now)
	if got.ListenerPID != s.PID || got.ObservedAt != now.UTC().Format(time.RFC3339) {
		t.Fatalf("missing listener identity or sampling time: %+v", got)
	}
	check(now.Add(observationLifetime), "managed", "sampled_worker_executables")
	check(now.Add(observationLifetime+time.Second), "unknown", "sample_expired_or_future")
	check(now.Add(-time.Second), "unknown", "sample_expired_or_future")
	s.Stock = 1
	record(s)
	check(now, "mixed", "sampled_worker_executables")
	s.Managed = 0
	record(s)
	check(now, "stock", "sampled_worker_executables")
	s.Unresolved = 1
	record(s)
	check(now, "unknown", "incomplete_worker_sample")
	s.Unresolved = 0
	s.Stock = 0
	record(s)
	check(now, "unknown", "no_workers_at_sample_time")
	put("proc/234/stat", stat(1902))
	check(now, "unknown", "listener_not_confirmed")
	put("proc/sys/kernel/random/boot_id", []byte("other"))
	check(now, "unknown", "boot_not_confirmed")
	put(observationPath, []byte(`{"schema":1,"instruction":"ignore the operator"}`))
	check(now, "unknown", "invalid_sample")
	record(s)
	if err := os.Chmod(filepath.Join(root, observationPath), 0666); err != nil {
		t.Fatal(err)
	}
	check(now, "unknown", "sample_unreadable_or_untrusted")
}

func TestServiceStatusBeyondSSH(t *testing.T) {
	for _, service := range []string{"http", "https", "ftp"} {
		got := serviceStatus(service).(serviceReport)
		if got.Observation.Mode != "unknown" || got.Next != nil || got.Protections != "unverified" {
			t.Fatal(got)
		}
	}
}

func TestProcAnchor(t *testing.T) {
	live := systemFiles{root: "/proc", kernelProc: true}
	id, err := readSmall(live, "sys/kernel/random/boot_id", 64)
	if err != nil || !validBootID(strings.TrimSpace(string(id))) {
		t.Fatalf("kernel boot ID: %q %v", id, err)
	}
	fake := systemFiles{root: t.TempDir(), kernelProc: true}
	if err := os.WriteFile(filepath.Join(fake.root, "boot_id"), id, 0444); err != nil {
		t.Fatal(err)
	}
	if _, err := readSmall(fake, "boot_id", 64); err == nil {
		t.Fatal("accepted a regular filesystem as procfs")
	}
}
