// SPDX-License-Identifier: BSD-2-Clause
//go:build linux

package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"runtime"
	"strconv"
	"strings"
	"syscall"
)

const (
	reviewedOpenSSH        = "1:10.0p1-7+deb13u4"
	managedVersion         = "1.1.1-1"
	previousManagedVersion = "1.1.0-1"
	statusPath             = "var/lib/dpkg/status"
	updatesPath            = "var/lib/dpkg/updates"
	managedDir             = "usr/lib/service-camouflage/openssh/"
)

type managedDigests struct {
	selector, payload string
}

type selectorPolicy struct {
	role, program, onMismatch string
	stock                     []binaryReceipt
	releases                  map[string]managedDigests
}

// Both evidence ZIPs have identical installed-binaries.sha256. Bind each
// selector and payload to the same release's selectors.sha256 and binaries.sha256.
var reviewedServer = selectorPolicy{
	role: "server", program: "sshd-session-managed", onMismatch: "stock_fallback",
	stock: []binaryReceipt{
		{"usr/sbin/sshd", "379c5c895b2728e249acd62417cc1388245af3da2ed1cba2e407deae40c32f9d"},
		{"usr/lib/openssh/sshd-auth", "2b1ca22b077b106a6fb02ed229c13b9311f392267bea2e4d42933934e3c06afa"},
		{"usr/lib/openssh/sshd-session", "22644ab3c1a193b15061851eef5475d02d5ccd492351599bccbf526a55e16a9a"},
	},
	releases: map[string]managedDigests{
		managedVersion: {
			selector: "522cebd83d69b7fd36bc2334afec6d2e897ab247040e8f2cf7795d734ed2d8d9",
			payload:  "85b4662ff8089f382ebeca318d294574051a9398fa588e67b9538cd5fc380efd",
		},
		previousManagedVersion: {
			selector: "7b081424bd84f118eea2687e12b6ae6dee2c43818cd97e78d75c4218644a40fb",
			payload:  "bad43266e18424961234ad623704d0cad6ff4051c491b5a636a034a1ecb07755",
		},
	},
}

var reviewedClient = selectorPolicy{
	role: "client", program: "ssh-managed", onMismatch: "would_stop",
	stock: []binaryReceipt{
		{"usr/bin/ssh", "af3b04ec5653755032fc18ad02445e4e51170e75d8bac4265647d423caa9a83e"},
		{"usr/bin/sftp", "82db87c4c00f6c817eb771b8a273bf81d35107f70c2bdb6c6af75a5f85c81e29"},
	},
	releases: map[string]managedDigests{
		managedVersion: {
			selector: "eac18ed6a6b57481c8b90359679cb03aa7d8fc478d537b8c0936d4d065f7725d",
			payload:  "3ca72bad6301f498f47257e8ad4ad2e168a4bbe242b70a2d57dd9f3988c6c231",
		},
		previousManagedVersion: {
			selector: "c09c94c6c336a7477e9c6bcaa8bd9d21cc534e814b0f51ee2189aa6b71bae666",
			payload:  "12574d0e5ae2c0177f55ce7ac5195f22adbef44f17973dab976eec4d6b8f6ef0",
		},
	},
}

type binaryReceipt struct {
	path, digest string
}

type sshQualification struct {
	Prediction     string `json:"selector_prediction"`
	Reason         string `json:"selector_reason"`
	OpenSSHVersion string `json:"openssh_server_version,omitempty"`
	ManagedVersion string `json:"managed_server_version,omitempty"`
}

type clientQualification struct {
	Prediction     string `json:"selector_prediction"`
	Reason         string `json:"selector_reason"`
	OpenSSHVersion string `json:"openssh_client_version,omitempty"`
	ManagedVersion string `json:"managed_client_version,omitempty"`
}

type systemFiles struct {
	root       string
	owner      uint32
	kernelProc bool
}

var errUntrusted = errors.New("system metadata is unavailable or inconsistent")

// All production paths originate in this binary. Open each directory relative
// to the preceding fd, rejecting symlinks (including intermediate components),
// writeable ancestors, non-regular data, and blocking special files.
func (fs systemFiles) open(path string, directory bool) (*os.File, error) {
	flags := syscall.O_RDONLY | syscall.O_NONBLOCK | syscall.O_NOFOLLOW | syscall.O_CLOEXEC
	fd, err := syscall.Open(fs.root, flags|syscall.O_DIRECTORY, 0)
	if err != nil {
		return nil, err
	}
	parts := strings.Split(path, "/")
	var procDevice uint64
	for i := 0; ; i++ {
		var st syscall.Stat_t
		isDir := i < len(parts) || directory
		expected := uint32(syscall.S_IFREG)
		if isDir {
			expected = syscall.S_IFDIR
		}
		if syscall.Fstat(fd, &st) != nil || st.Mode&syscall.S_IFMT != expected || st.Mode&0022 != 0 {
			syscall.Close(fd)
			return nil, errUntrusted
		}
		// In a user namespace kernel-owned procfs entries can have the
		// overflow UID. Trust the kernel filesystem, never a substituted
		// regular file. Package metadata and operator records still require
		// a trusted owner on every component.
		if fs.kernelProc {
			var mount syscall.Statfs_t
			if i == 0 {
				procDevice = st.Dev
			}
			const procSuperMagic = 0x9fa0
			if syscall.Fstatfs(fd, &mount) != nil || mount.Type != procSuperMagic || st.Dev != procDevice {
				syscall.Close(fd)
				return nil, errUntrusted
			}
		} else if st.Uid != fs.owner {
			syscall.Close(fd)
			return nil, errUntrusted
		}
		if i == len(parts) {
			return os.NewFile(uintptr(fd), path), nil
		}
		name := parts[i]
		if name == "" || name == "." || name == ".." || name == ".ssh" {
			syscall.Close(fd)
			return nil, errUntrusted
		}
		nextFlags := flags
		if i+1 < len(parts) || directory {
			nextFlags |= syscall.O_DIRECTORY
		}
		next, err := syscall.Openat(fd, name, nextFlags, 0)
		syscall.Close(fd)
		if err != nil {
			return nil, err
		}
		fd = next
	}
}

// Snapshot identity excludes atime, which our reads may update.
type fileStamp struct {
	dev, ino uint64
	mode     uint32
	size     int64
	ctime    syscall.Timespec
}

func stamp(f *os.File) (fileStamp, error) {
	var s syscall.Stat_t
	if err := syscall.Fstat(int(f.Fd()), &s); err != nil {
		return fileStamp{}, err
	}
	return fileStamp{s.Dev, s.Ino, s.Mode, s.Size, s.Ctim}, nil
}

type statusSnapshot struct {
	fs     systemFiles
	stamps map[string]fileStamp
}

func (s statusSnapshot) open(path string, dir bool) (*os.File, fileStamp, error) {
	f, err := s.fs.open(path, dir)
	if err != nil {
		return nil, fileStamp{}, err
	}
	first, err := stamp(f)
	if err != nil {
		f.Close()
		return nil, fileStamp{}, err
	}
	s.stamps[path] = first
	return f, first, nil
}

func (s statusSnapshot) stable() bool {
	for path, before := range s.stamps {
		f, err := s.fs.open(path, before.mode&syscall.S_IFMT == syscall.S_IFDIR)
		if err != nil {
			return false
		}
		after, err := stamp(f)
		f.Close()
		if err != nil || before != after {
			return false
		}
	}
	return true
}

func (s statusSnapshot) cleanJournal() bool {
	f, _, err := s.open(updatesPath, true)
	if err != nil {
		return false
	}
	defer f.Close()
	_, err = f.Readdirnames(1)
	return err == io.EOF
}

func (s statusSnapshot) debian13() bool {
	f, st, err := s.open("usr/lib/os-release", false)
	if err != nil {
		return false
	}
	defer f.Close()
	const limit = 16 << 10
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || len(data) > limit || int64(len(data)) != st.size {
		return false
	}
	var id, version string
	for _, line := range strings.Split(string(data), "\n") {
		field, value, _ := strings.Cut(line, "=")
		switch field {
		case "ID":
			id = value
		case "VERSION_ID":
			version = value
		}
	}
	return (id == "debian" || id == `"debian"` || id == "'debian'") &&
		(version == "13" || version == `"13"` || version == "'13'")
}

func (s statusSnapshot) binaryMatches(item binaryReceipt) (bool, error) {
	f, before, err := s.open(item.path, false)
	if err != nil {
		return false, err
	}
	defer f.Close()
	const limit = 32 << 20
	if before.size <= 0 || before.size > limit || before.mode&0111 != 0111 {
		return false, errUntrusted
	}
	sum := sha256.New()
	n, err := io.Copy(sum, io.LimitReader(f, limit+1))
	if err != nil || n != before.size {
		return false, errUntrusted
	}
	return hex.EncodeToString(sum.Sum(nil)) == item.digest, nil
}

// The public client command is the one symlink shipped in the package. Read
// its literal target relative to a checked directory without following it.
// stable() also checks the directory for replacements during verification.
func (s statusSnapshot) clientLinkMatches() bool {
	dir, _, err := s.open("usr/bin", true)
	if err != nil {
		return false
	}
	defer dir.Close()
	link, err := os.Readlink("/proc/self/fd/" + strconv.Itoa(int(dir.Fd())) + "/ssh-managed")
	return err == nil && link == "../lib/service-camouflage/openssh/ssh-managed"
}

type packageRecord struct {
	name, arch, status, version string
}

func versionValid(v string) bool {
	if len(v) == 0 || len(v) > 128 || v[0] < '0' || v[0] > '9' {
		return false
	}
	for _, c := range v {
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || strings.ContainsRune(".:+~-", c)) {
			return false
		}
	}
	return true
}

func (s statusSnapshot) packages() (map[string]packageRecord, error) {
	const limit = 64 << 20
	f, st, err := s.open(statusPath, false)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	if st.size <= 0 || st.size > limit {
		return nil, errUntrusted
	}
	input := &io.LimitedReader{R: f, N: limit + 1}
	scanner := bufio.NewScanner(input)
	records := make(map[string]packageRecord)
	var current packageRecord
	save := func() error {
		if current.arch == "amd64" {
			switch current.name {
			case "openssh-server", "service-camouflage-openssh-server", "openssh-client", "service-camouflage-openssh-client":
				if _, duplicate := records[current.name]; duplicate || !versionValid(current.version) {
					return errUntrusted
				}
				records[current.name] = current
			}
		}
		current = packageRecord{}
		return nil
	}
	for scanner.Scan() {
		line := scanner.Text()
		if line == "" {
			if err := save(); err != nil {
				return nil, err
			}
			continue
		}
		if line[0] == ' ' || line[0] == '\t' {
			continue
		}
		key, v, ok := strings.Cut(line, ":")
		if !ok {
			return nil, errUntrusted
		}
		var dest *string
		switch key {
		case "Package":
			dest = &current.name
		case "Architecture":
			dest = &current.arch
		case "Status":
			dest = &current.status
		case "Version":
			dest = &current.version
		default:
			continue
		}
		if *dest != "" {
			return nil, errUntrusted
		}
		*dest = strings.TrimSpace(v)
	}
	if scanner.Err() != nil || input.N == 0 {
		return nil, errUntrusted
	}
	return records, save()
}

func (r packageRecord) installed() bool {
	parts := strings.Fields(r.status)
	return len(parts) == 3 && parts[1] == "ok" && parts[2] == "installed"
}

func sshFileEligibility() sshQualification {
	return localEligibility(reviewedServer)["server"]
}

func localEligibility(policies ...selectorPolicy) map[string]sshQualification {
	return inspectPackages(systemFiles{root: "/", owner: 0}, policies...)
}

// Both roles in a status response must come from the same stable snapshot.
// Standalone client checks and server evidence only read their own binaries.
func inspectPackages(fs systemFiles, policies ...selectorPolicy) map[string]sshQualification {
	results := make(map[string]sshQualification, len(policies))
	unknown := func(reason string) map[string]sshQualification {
		for _, policy := range policies {
			results[policy.role] = sshQualification{Prediction: "unknown", Reason: reason}
		}
		return results
	}
	if runtime.GOARCH != "amd64" {
		return unknown("unsupported_architecture")
	}
	check := statusSnapshot{fs: fs, stamps: make(map[string]fileStamp)}
	if !check.cleanJournal() {
		return unknown("dpkg_journal_pending_or_unreadable")
	}
	records, err := check.packages()
	if err != nil {
		return unknown("dpkg_metadata_unverified")
	}
	debian := check.debian13()
	for _, policy := range policies {
		results[policy.role] = check.qualify(policy, records, debian)
	}
	if !check.stable() {
		return unknown("installation_changed_during_check")
	}
	return results
}

func (s statusSnapshot) qualify(policy selectorPolicy, records map[string]packageRecord, debian bool) sshQualification {
	role := policy.role
	vendor := records["openssh-"+role]
	addon := records["service-camouflage-openssh-"+role]
	pair, supported := policy.releases[addon.version]
	report := func(prediction, reason string) sshQualification {
		return sshQualification{Prediction: prediction, Reason: reason, ManagedVersion: addon.version, OpenSSHVersion: vendor.version}
	}
	switch {
	case addon.name == "":
		return report("unknown", "managed_"+role+"_package_absent")
	case !addon.installed():
		return report("unknown", "managed_"+role+"_package_not_configured")
	case !supported:
		return report("unknown", "managed_"+role+"_package_not_reviewed")
	case !vendor.installed():
		return report("unknown", "openssh_"+role+"_package_not_configured")
	case !debian:
		return report("unknown", "unsupported_or_unverified_distribution")
	case role == "client" && !s.clientLinkMatches():
		return report("unknown", "client_command_unverified")
	}
	// Do not predict a fallback or refusal until the selector itself is known.
	ok, err := s.binaryMatches(binaryReceipt{managedDir + policy.program, pair.selector})
	if err != nil {
		return report("unknown", "system_binary_unverified")
	}
	if !ok {
		return report("unknown", "unrecognized_selector")
	}
	if vendor.version != reviewedOpenSSH {
		return report(policy.onMismatch, "openssh_version_not_qualified")
	}
	payload := binaryReceipt{managedDir + "qualified/" + policy.program, pair.payload}
	for _, item := range append([]binaryReceipt{payload}, policy.stock...) {
		ok, err := s.binaryMatches(item)
		if err != nil {
			return report("unknown", "system_binary_unverified")
		}
		if !ok {
			return report(policy.onMismatch, "qualified_digest_mismatch")
		}
	}
	return report("managed_eligible", "release_files_match")
}
