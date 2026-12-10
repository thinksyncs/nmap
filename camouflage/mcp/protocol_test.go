// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func handshake(version string) string {
	return fmt.Sprintf(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":%q,"clientInfo":{"name":"test","version":"1"},"capabilities":{}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
`, version)
}

func exchange(t *testing.T, input string) []rawObject {
	t.Helper()
	var out bytes.Buffer
	if err := serve(strings.NewReader(input), &out); err != nil {
		t.Fatal(err)
	}
	var replies []rawObject
	for _, line := range bytes.Split(bytes.TrimSpace(out.Bytes()), []byte("\n")) {
		if len(line) == 0 {
			continue
		}
		var obj rawObject
		if err := json.Unmarshal(line, &obj); err != nil {
			t.Fatalf("invalid response: %v", err)
		}
		replies = append(replies, obj)
	}
	return replies
}

func TestInitializationAndCatalog(t *testing.T) {
	for _, version := range []string{latestProtocol, "2025-06-18", "2025-03-26", "2099-01-01"} {
		t.Run(version, func(t *testing.T) {
			input := handshake(version) + `{"jsonrpc":"2.0","id":"catalog","method":"tools/list"}`
			r := exchange(t, input)
			if len(r) != 2 {
				t.Fatalf("got %d replies", len(r))
			}
			result := readObject(r[0]["result"])
			wantVersion := version
			if version == "2099-01-01" {
				wantVersion = latestProtocol
			}
			if readString(result["protocolVersion"]) != wantVersion || string(result["capabilities"]) != `{"tools":{}}` {
				t.Fatalf("unexpected negotiation: %s", r[0]["result"])
			}
			var catalog struct {
				Tools []struct {
					Name        string
					Annotations map[string]bool
					InputSchema struct {
						AdditionalProperties bool
						Required             []string
					}
				}
			}
			if err := json.Unmarshal(r[1]["result"], &catalog); err != nil {
				t.Fatal(err)
			}
			if len(catalog.Tools) != 2 || catalog.Tools[0].Name != "get_service_status" || catalog.Tools[1].Name != "get_verification_results" {
				t.Fatal("unexpected tool catalog")
			}
			for _, tool := range catalog.Tools {
				if !tool.Annotations["readOnlyHint"] || tool.Annotations["openWorldHint"] || tool.InputSchema.AdditionalProperties ||
					!reflect.DeepEqual(tool.InputSchema.Required, []string{"service"}) {
					t.Fatalf("unexpected schema or hints: %+v", tool)
				}
			}
		})
	}
}

func TestRejectedCalls(t *testing.T) {
	for _, args := range []string{`{}`, `null`, `["ssh"]`, `{"service":"SSH"}`,
		`{"Service":"ssh"}`, `{"service":"ssh","mode":"enable"}`, `{"service":{}}`, `{"service":"https://example.com"}`} {
		r := exchange(t, handshake(latestProtocol)+fmt.Sprintf(`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_service_status","arguments":%s}}`, args))
		if string(readObject(r[1]["result"])["isError"]) != "true" {
			t.Fatal("accepted arguments", args)
		}
	}
	r := exchange(t, handshake(latestProtocol)+`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"set_mode","arguments":{"service":"ssh"}}}
{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"file:///etc/passwd"}}
{"jsonrpc":"2.0","id":4,"method":"initialize"}
{"jsonrpc":"2.0","method":"tools/call","params":{"name":"get_service_status","arguments":{"service":"http"}}}
{"jsonrpc":"2.0","method":"notifications/unknown"}
{"jsonrpc":"2.0","id":"unexpected","result":{}}
`)
	if len(r) != 4 {
		t.Fatalf("got %d replies", len(r))
	}
	for i, code := range []string{"-32602", "-32601", "-32600"} {
		if string(readObject(r[i+1]["error"])["code"]) != code {
			t.Fatalf("response %d: %v", i+1, r[i+1])
		}
	}
}

func TestInputFramingAndLifecycle(t *testing.T) {
	r := exchange(t, strings.Repeat("x", 2*maxFrame)+`
not-json
{}
{"jsonrpc":"2.0","id":null,"method":"ping"}
{"jsonrpc":"2.0","id":0,"method":"tools/list"}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":1,"method":"tools/list"}
{"jsonrpc":"2.0","id":9007199254740993,"method":"ping"}
`)
	if len(r) != 7 {
		t.Fatalf("got %d replies", len(r))
	}
	for i, code := range []string{"-32700", "-32700", "-32600", "-32600", "-32600", "-32600"} {
		if string(readObject(r[i]["error"])["code"]) != code {
			t.Fatalf("response %d: %v", i, r[i])
		}
	}
	if string(r[6]["result"]) != "{}" || string(r[6]["id"]) != "9007199254740993" {
		t.Fatalf("framing/ID loss: %v", r[6])
	}
}

func TestAmbiguousOrDeepRequests(t *testing.T) {
	for _, msg := range []string{
		`{"jsonrpc":"2.0","id":1,"id":2,"method":"ping"}`,
		`{"jsonrpc":"2.0","id":2,"method":"set_mode","method":"tools/list"}`,
		`{"jsonrpc":"2.0","id":2,"method":"ping","result":{}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_service_status","arguments":{"service":"http","serv\u0069ce":"ssh"}}}`,
		`{"jsonrpc":"2.0","id":2,"method":"ping","params":{"_meta":` + strings.Repeat("[", 66) + "0" + strings.Repeat("]", 66) + "}}",
	} {
		r := exchange(t, handshake(latestProtocol)+msg+"\n"+`{"jsonrpc":"2.0","id":3,"method":"ping"}`)
		if len(r) != 3 || string(r[1]["id"]) != "null" || string(readObject(r[1]["error"])["code"]) != "-32600" || string(r[2]["id"]) != "3" {
			t.Fatalf("did not reject ambiguous input and recover: %v", r)
		}
	}
}

func TestBatchVersionBoundary(t *testing.T) {
	const batch = `[{"jsonrpc":"2.0","id":2,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/cancelled"}]`
	var out bytes.Buffer
	if err := serve(strings.NewReader(handshake("2025-03-26")+batch), &out); err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 2 || lines[1] != `[{"id":2,"jsonrpc":"2.0","result":{}}]` {
		t.Fatalf("unexpected batch response: %s", out.String())
	}
	r := exchange(t, handshake(latestProtocol)+batch)
	if string(readObject(r[1]["error"])["code"]) != "-32600" {
		t.Fatal("accepted removed batch format")
	}
	large := "[" + strings.Repeat(`{"jsonrpc":"2.0","id":1,"method":"ping"},`, 32) + `{"jsonrpc":"2.0","id":2,"method":"ping"}]`
	r = exchange(t, handshake("2025-03-26")+large)
	if len(r) != 2 || string(readObject(r[1]["error"])["code"]) != "-32600" {
		t.Fatal("accepted oversized batch")
	}
}

func TestBatchCachesObservationsOnlyWithinOneFrame(t *testing.T) {
	p := protocol{version: "2025-03-26", ready: true}
	key := callKey{"get_service_status", "ssh"}
	cache := map[callKey]rpcObject{key: {"content": "already measured"}}
	raw := json.RawMessage(`{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_service_status","arguments":{"service":"ssh"}}}`)
	cached := p.message(raw, cache).(rpcObject)
	if cached["result"].(rpcObject)["content"] != "already measured" || string(cached["id"].(json.RawMessage)) != "7" {
		t.Fatal("batch did not reuse the observation with the correct request ID")
	}
	fresh := p.frame(raw).(rpcObject)
	if _, stale := fresh["result"].(rpcObject)["content"].(string); stale {
		t.Fatal("batch observation escaped the input frame")
	}
}

func TestReportEncoding(t *testing.T) {
	for _, version := range []string{latestProtocol, "2025-03-26"} {
		// These fixed methods and supported services are the same entry points used by clients.
		for _, tool := range []string{"get_service_status", "get_verification_results"} {
			r := exchange(t, handshake(version)+fmt.Sprintf(`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":%q,"arguments":{"service":"http"}}}`, tool))
			result := readObject(r[1]["result"])
			var content []struct{ Type, Text string }
			if err := json.Unmarshal(result["content"], &content); err != nil || len(content) != 1 || content[0].Type != "text" {
				t.Fatal("missing content", result)
			}
			if readObject([]byte(content[0].Text)) == nil {
				t.Fatal("missing JSON report")
			}
			if version == latestProtocol && string(result["structuredContent"]) != content[0].Text {
				t.Fatal("structured and text reports differ")
			}
			if version == "2025-03-26" && result["structuredContent"] != nil {
				t.Fatal("unsupported structured payload")
			}
		}
	}
}
