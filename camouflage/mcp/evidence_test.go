// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"testing"
	"time"
)

func TestVerificationDoesNotAttestHost(t *testing.T) {
	for _, service := range []string{"http", "https", "ssh", "ftp"} {
		record := testRecords[service]
		when, err := time.Parse(time.RFC3339, record.TestedAt)
		if err != nil {
			t.Fatal(err)
		}
		for _, prediction := range []string{"managed_eligible", "stock_fallback", "unknown"} {
			server := sshQualification{Prediction: prediction, ManagedVersion: managedVersion, OpenSSHVersion: reviewedOpenSSH}
			got := reportFromRecord(service, record, when, server)
			if got.HostProtections != "unverified" || got.Record == nil || got.Freshness != "within_window" {
				t.Fatalf("service %s, prediction %s: %#v", service, prediction, got)
			}
			want := "unverified"
			if service == "ssh" && prediction == "managed_eligible" {
				want = "matches_tested_server_files"
			}
			if service == "ssh" && prediction == "stock_fallback" {
				want = "outside_managed_qualification"
			}
			if got.BuildBinding != want {
				t.Errorf("service %s, prediction %s: got %s, want %s", service, prediction, got.BuildBinding, want)
			}
		}
	}
}

func TestSSHReleaseEvidence(t *testing.T) {
	// The same host can update its Debian and managed packages independently.
	// Even a positive selector prediction must bind to the actual test release.
	now := time.Date(2027, 1, 10, 0, 0, 0, 0, time.UTC)
	for _, tc := range []struct {
		addon, vendor, prediction  string
		record, freshness, binding string
	}{
		{previousManagedVersion, reviewedOpenSSH, "managed_eligible", "1.1.0-1", "stale", "matches_tested_server_files"},
		{managedVersion, reviewedOpenSSH, "managed_eligible", "1.1.1-1", "within_window", "matches_tested_server_files"},
		{managedVersion, "1:10.6p2-1~bpo13+1", "stock_fallback", "1.1.1-1", "within_window", "outside_managed_qualification"},
		{managedVersion, "1:10.6p2-1~bpo13+1", "managed_eligible", "1.1.1-1", "within_window", "unverified"},
		{previousManagedVersion, reviewedOpenSSH, "unknown", "1.1.0-1", "stale", "unverified"},
		{"1.1.2-1", reviewedOpenSSH, "managed_eligible", "1.1.1-1", "within_window", "unverified"},
		{"", "", "unknown", "1.1.1-1", "within_window", "unverified"},
	} {
		server := sshQualification{ManagedVersion: tc.addon, OpenSSHVersion: tc.vendor, Prediction: tc.prediction}
		record := historicalRecord("ssh", server.ManagedVersion)
		got := reportFromRecord("ssh", record, now, server)
		if got.Record == nil || got.Record.Versions["managed_packages"] != tc.record ||
			got.Freshness != tc.freshness || got.BuildBinding != tc.binding || got.HostProtections != "unverified" {
			t.Errorf("server %+v: got %+v, record %v", server, got, record.Versions)
		}
	}
}

func TestVerificationEvidenceAge(t *testing.T) {
	record := testRecords["ssh"]
	server := sshQualification{Prediction: "managed_eligible", ManagedVersion: managedVersion, OpenSSHVersion: reviewedOpenSSH}
	when, err := time.Parse(time.RFC3339, record.TestedAt)
	if err != nil {
		t.Fatal(err)
	}
	window := time.Hour * 24 * evidenceMaxAgeDays
	for _, trial := range []struct {
		delta time.Duration
		want  string
	}{
		{-time.Second, "unverified"},
		{0, "within_window"},
		{window, "within_window"},
		{window + time.Second, "stale"},
	} {
		got := reportFromRecord("ssh", record, when.Add(trial.delta), server)
		if got.Freshness != trial.want || got.HostProtections != "unverified" {
			t.Errorf("age %v: %#v", trial.delta, got)
		}
	}
	incomplete := record
	incomplete.Sources = nil
	for _, missing := range []testRecord{{}, incomplete} {
		got := reportFromRecord("ssh", missing, when, server)
		if got.Freshness != "unverified" || got.Record != nil || got.BuildBinding != "unverified" || got.AgeDays != nil {
			t.Errorf("incomplete record: %#v", got)
		}
	}
}
