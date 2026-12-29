// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func TestJobCheckExitCodes(t *testing.T) {
	for _, tc := range []struct {
		prediction string
		code       int
	}{
		{"managed_eligible", 0},
		{"would_stop", 1},
		{"unknown", 2},
		{"stock_fallback", 2},
	} {
		var output bytes.Buffer
		client := clientQualification{Prediction: tc.prediction, Reason: "fixture", ManagedVersion: managedVersion, OpenSSHVersion: reviewedOpenSSH}
		code, err := writeClientCheck(&output, client)
		var report map[string]string
		if err != nil || code != tc.code || json.Unmarshal(output.Bytes(), &report) != nil ||
			len(report) != 4 || report["selector_prediction"] != tc.prediction || report["selector_reason"] != client.Reason ||
			report["managed_client_version"] != managedVersion || report["openssh_client_version"] != reviewedOpenSSH {
			t.Errorf("%s: code %d, error %v, output %q", tc.prediction, code, err, output.String())
		}
	}
}

func TestCredentialChecks(t *testing.T) {
	const normal = "Uid: 1001 1001 1001 1001\nGid: 1001 1001 1001 1001\nGroups: 1001 1010\nCapPrm: 0000000000000000\nCapEff: 0000000000000000\nCapInh: 0\nCapAmb: 0\nCapBnd: 00000000ffffffff\n"
	if err := checkCredentials(normal); err != nil {
		t.Fatal(err)
	}
	for _, status := range []string{
		"", strings.Replace(normal, "Uid: 1001 1001 1001 1001", "Uid: 1001 1001 0 1001", 1),
		strings.Replace(normal, "Gid: 1001 1001 1001 1001", "Gid: 1001 10 10 10", 1),
		strings.Replace(normal, "Groups: 1001 1010", "Groups: 1001 0", 1),
		strings.Replace(normal, "CapPrm: 0000000000000000", "CapPrm: 0000000000000001", 1),
		strings.Replace(normal, "CapEff: 0000000000000000", "CapEff: 0000000000000001", 1),
		strings.Replace(normal, "CapAmb: 0", "CapAmb: 1", 1),
		strings.Replace(normal, "CapInh: 0", "CapInh: 1", 1),
		strings.Replace(normal, "CapPrm:", "Unexpected:", 1),
	} {
		if checkCredentials(status) == nil {
			t.Fatalf("accepted unsafe or unreadable credentials: %s", status)
		}
	}
}
