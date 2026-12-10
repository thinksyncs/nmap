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

func run() error {
	if len(os.Args) != 1 {
		return errors.New("run service-camouflage-mcp without arguments over stdio")
	}
	if runtime.GOOS != "linux" || os.Getuid() == 0 || os.Geteuid() == 0 {
		return errors.New("run as an ordinary Linux user")
	}
	status, err := os.ReadFile("/proc/self/status")
	if err != nil {
		return errors.New("cannot read process credentials")
	}
	if err := checkCredentials(string(status)); err != nil {
		return err
	}
	return serve(os.Stdin, os.Stdout)
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "service-camouflage-mcp:", err)
		os.Exit(1)
	}
}
