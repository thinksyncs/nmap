// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"strings"
	"testing"
)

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
