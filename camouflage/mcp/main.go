// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"runtime"
	"strconv"
	"strings"
)

const maxFrame = 64 * 1024

// A saved privileged identity or a permitted capability can be made effective
// later. Check the saved and filesystem identities as well as the active ones.
func checkCredentials(status string) error {
	needed := map[string]bool{
		"Uid:": false, "Gid:": false, "Groups:": false, "CapPrm:": false, "CapEff:": false, "CapInh:": false, "CapAmb:": false,
	}
	for _, line := range strings.Split(status, "\n") {
		f := strings.Fields(line)
		if len(f) == 0 {
			continue
		}
		switch f[0] {
		case "Uid:", "Gid:":
			if len(f) != 5 {
				return errors.New("cannot verify process identity")
			}
			for _, id := range f[1:] {
				n, err := strconv.ParseUint(id, 10, 32)
				if err != nil || n == 0 || id != f[1] {
					return errors.New("run as an ordinary user without set-ID privileges")
				}
			}
		case "Groups:":
			for _, id := range f[1:] {
				if n, err := strconv.ParseUint(id, 10, 32); err != nil || n == 0 {
					return errors.New("run without membership in the root group")
				}
			}
		case "CapPrm:", "CapEff:", "CapInh:", "CapAmb:":
			if len(f) != 2 {
				return errors.New("cannot verify process capabilities")
			}
			n, err := strconv.ParseUint(f[1], 16, 64)
			if err != nil || n != 0 {
				return errors.New("run without Linux capabilities")
			}
		default:
			continue
		}
		needed[f[0]] = true
	}
	for _, seen := range needed {
		if !seen {
			return errors.New("cannot verify process credentials")
		}
	}
	return nil
}

func serve(input io.Reader, output io.Writer) error {
	inputLines := bufio.NewReaderSize(input, maxFrame)
	encoder := json.NewEncoder(output)
	var session protocol
	for {
		line, err := inputLines.ReadSlice('\n')
		var result any
		if errors.Is(err, bufio.ErrBufferFull) {
			// Discard the rest of this line. Never interpret a fragment as a
			// separate request or allocate a buffer proportional to its length.
			for errors.Is(err, bufio.ErrBufferFull) {
				_, err = inputLines.ReadSlice('\n')
			}
			result = failure(nil, -32700, "Message exceeds 64 KiB")
		} else if len(line) != 0 {
			result = session.frame(bytes.TrimSpace(line))
		}
		if result != nil {
			if writeErr := encoder.Encode(result); writeErr != nil {
				return writeErr
			}
		}
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
	}
}

func requireOrdinaryUser() error {
	if runtime.GOOS != "linux" || os.Getuid() == 0 || os.Geteuid() == 0 {
		return errors.New("run as an ordinary Linux user")
	}
	status, err := os.ReadFile("/proc/self/status")
	if err != nil {
		return errors.New("cannot read process credentials")
	}
	return checkCredentials(string(status))
}

func writeClientCheck(output io.Writer, client clientQualification) (int, error) {
	if err := json.NewEncoder(output).Encode(client); err != nil {
		return 2, err
	}
	switch client.Prediction {
	case "managed_eligible":
		return 0, nil
	case "would_stop":
		return 1, nil
	default:
		return 2, nil
	}
}

func run(args []string) (int, error) {
	if err := requireOrdinaryUser(); err != nil {
		return 2, err
	}
	switch {
	case len(args) == 0:
		return 0, serve(os.Stdin, os.Stdout)
	case len(args) == 1 && args[0] == "--check-ssh-client":
		client := localEligibility(reviewedClient)["client"]
		return writeClientCheck(os.Stdout, clientQualification(client))
	default:
		return 2, errors.New("usage: service-camouflage-mcp [--check-ssh-client]")
	}
}

func main() {
	code, err := run(os.Args[1:])
	if err != nil {
		fmt.Fprintln(os.Stderr, "service-camouflage-mcp:", err)
		os.Exit(2)
	}
	os.Exit(code)
}
