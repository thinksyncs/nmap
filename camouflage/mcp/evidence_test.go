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
			got := reportFromRecord(service, record, when, prediction)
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

func TestVerificationEvidenceAge(t *testing.T) {
	record := testRecords["ssh"]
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
		got := reportFromRecord("ssh", record, when.Add(trial.delta), "managed_eligible")
		if got.Freshness != trial.want || got.HostProtections != "unverified" {
			t.Errorf("age %v: %#v", trial.delta, got)
		}
	}
	incomplete := record
	incomplete.Sources = nil
	for _, missing := range []testRecord{{}, incomplete} {
		got := reportFromRecord("ssh", missing, when, "managed_eligible")
		if got.Freshness != "unverified" || got.Record != nil || got.BuildBinding != "unverified" || got.AgeDays != nil {
			t.Errorf("incomplete record: %#v", got)
		}
	}
}
