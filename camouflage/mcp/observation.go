// SPDX-License-Identifier: BSD-2-Clause
//go:build linux

package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"time"
)

const observationPath = "run/service-camouflage-mcp/ssh.json"
const observationLifetime = 60 * time.Second

type workerObservation struct {
	Mode        string `json:"mode"`
	Reason      string `json:"reason"`
	ObservedAt  string `json:"observed_at,omitempty"`
	ListenerPID int    `json:"listener_pid,omitempty"`
	Managed     int    `json:"managed_workers,omitempty"`
	Stock       int    `json:"stock_workers,omitempty"`
	Unresolved  int    `json:"unresolved_children,omitempty"`
}

type serviceReport struct {
	Service     string               `json:"service"`
	Observation workerObservation    `json:"observed_sessions"`
	Next        *sshQualification    `json:"next_session,omitempty"`
	LocalClient *clientQualification `json:"local_client,omitempty"`
	Protections string               `json:"current_host_protections"`
}

func serviceStatus(service string) any {
	result := serviceReport{Service: service, Protections: "unverified", Observation: unknownObservation("no_local_observer")}
	if service == "ssh" {
		eligibility := localEligibility(reviewedServer, reviewedClient)
		next := eligibility["server"]
		client := clientQualification(eligibility["client"])
		result.Next = &next
		result.LocalClient = &client
		result.Observation = readWorkerObservation(systemFiles{root: "/", owner: 0}, systemFiles{root: "/proc", kernelProc: true}, time.Now())
	}
	return result
}

func unknownObservation(reason string) workerObservation {
	return workerObservation{Mode: "unknown", Reason: reason}
}

func readSmall(files systemFiles, path string, limit int64) ([]byte, error) {
	f, err := files.open(path, false)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err == nil && int64(len(data)) > limit {
		err = errUntrusted
	}
	return data, err
}

// Only these fields, types and bounds can cross the operator-to-MCP boundary.
// JSON fields from the host are never forwarded as instructions or free text.
type sample struct {
	Schema     int    `json:"schema"`
	Boot       string `json:"boot_id"`
	Timestamp  int64  `json:"observed_unix"`
	PID        int    `json:"listener_pid"`
	Start      uint64 `json:"listener_start_ticks"`
	Managed    int    `json:"managed_sessions"`
	Stock      int    `json:"stock_sessions"`
	Unresolved int    `json:"unresolved_children"`
}

func validBootID(id string) bool {
	if len(id) != 36 {
		return false
	}
	for i, c := range id {
		switch i {
		case 8, 13, 18, 23:
			if c != '-' {
				return false
			}
		default:
			if !(c >= 'a' && c <= 'f' || c >= '0' && c <= '9') {
				return false
			}
		}
	}
	return true
}

func parseSample(data []byte) (sample, bool) {
	if !uniqueFields(json.NewDecoder(bytes.NewReader(data)), 0) {
		return sample{}, false
	}
	fields := readObject(data)
	for _, name := range []string{"schema", "boot_id", "observed_unix", "listener_pid", "listener_start_ticks", "managed_sessions", "stock_sessions", "unresolved_children"} {
		if fields[name] == nil || bytes.Equal(fields[name], []byte("null")) {
			return sample{}, false
		}
	}
	if len(fields) != 8 {
		return sample{}, false
	}
	// Negative defaults distinguish an omitted count from an observed zero.
	s := sample{Managed: -1, Stock: -1, Unresolved: -1}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if dec.Decode(&s) != nil || dec.Decode(new(any)) != io.EOF || s.Schema != 1 ||
		!validBootID(s.Boot) || s.PID <= 1 || s.PID > 4194304 || s.Start == 0 || s.Timestamp <= 0 ||
		s.Managed < 0 || s.Managed > 256 || s.Stock < 0 || s.Stock > 256 ||
		s.Unresolved < 0 || s.Unresolved > 256 || s.Managed+s.Stock+s.Unresolved > 256 {
		return sample{}, false
	}
	return s, true
}

func listenerMatches(stat []byte, s sample) bool {
	line := string(stat)
	left, right := strings.IndexByte(line, '('), strings.LastIndexByte(line, ')')
	if left <= 0 || right <= left || strings.TrimSpace(line[:left]) != strconv.Itoa(s.PID) {
		return false
	}
	fields := strings.Fields(line[right+1:]) // state is field 3; starttime is field 22.
	if len(fields) < 20 || fields[0] == "Z" || fields[0] == "X" {
		return false
	}
	start, err := strconv.ParseUint(fields[19], 10, 64)
	return err == nil && start == s.Start
}

func readWorkerObservation(files, proc systemFiles, now time.Time) workerObservation {
	data, err := readSmall(files, observationPath, 2048)
	if os.IsNotExist(err) {
		return unknownObservation("no_operator_sample")
	}
	if err != nil {
		return unknownObservation("sample_unreadable_or_untrusted")
	}
	s, ok := parseSample(data)
	if !ok {
		return unknownObservation("invalid_sample")
	}
	at := time.Unix(s.Timestamp, 0).UTC()
	if at.After(now) || now.Sub(at) > observationLifetime {
		return unknownObservation("sample_expired_or_future")
	}
	boot, err := readSmall(proc, "sys/kernel/random/boot_id", 64)
	if err != nil || strings.TrimSpace(string(boot)) != s.Boot {
		return unknownObservation("boot_not_confirmed")
	}
	stat, err := readSmall(proc, fmt.Sprintf("%d/stat", s.PID), 4096)
	if err != nil || !listenerMatches(stat, s) {
		return unknownObservation("listener_not_confirmed")
	}

	// Each count describes a worker at collection time, not an authenticated
	// identity, a guarantee about future sessions or a check of the client.
	result := workerObservation{Mode: "unknown", ObservedAt: at.Format(time.RFC3339), ListenerPID: s.PID,
		Managed: s.Managed, Stock: s.Stock, Unresolved: s.Unresolved}
	switch {
	case s.Unresolved > 0:
		result.Reason = "incomplete_worker_sample"
	case s.Managed > 0 && s.Stock > 0:
		result.Mode, result.Reason = "mixed", "sampled_worker_executables"
	case s.Managed > 0:
		result.Mode, result.Reason = "managed", "sampled_worker_executables"
	case s.Stock > 0:
		result.Mode, result.Reason = "stock", "sampled_worker_executables"
	default:
		result.Reason = "no_workers_at_sample_time"
	}
	return result
}
