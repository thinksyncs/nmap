// SPDX-License-Identifier: BSD-2-Clause
package main

import (
	"bytes"
	"encoding/json"
	"unicode/utf8"
)

const (
	latestProtocol = "2025-11-25"
	serverVersion  = "0.2.0"
)

type rpcObject = map[string]any
type rawObject = map[string]json.RawMessage
type callKey struct{ tool, service string }

type protocol struct {
	version string
	ready   bool
}

func failure(id json.RawMessage, code int, message string) rpcObject {
	return rpcObject{"jsonrpc": "2.0", "id": id, "error": rpcObject{"code": code, "message": message}}
}

func success(id json.RawMessage, result any) rpcObject {
	return rpcObject{"jsonrpc": "2.0", "id": id, "result": result}
}

func readObject(raw json.RawMessage) rawObject {
	var obj rawObject
	if json.Unmarshal(raw, &obj) != nil {
		return nil
	}
	return obj
}

func readString(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	return s
}

// A request ID is a string or integer. Preserve its original representation
// even when the value exceeds JavaScript's or Go's floating-point precision.
func validID(raw json.RawMessage) bool {
	if len(raw) == 0 {
		return false
	}
	if raw[0] == '"' {
		return true
	}
	digits := bytes.TrimPrefix(raw, []byte("-"))
	return len(digits) > 0 && len(bytes.Trim(digits, "0123456789")) == 0
}

// encoding/json normally keeps the last occurrence of a key. A command
// boundary needs one unambiguous interpretation, including escaped key names.
// The input has already passed json.Valid.
func uniqueFields(dec *json.Decoder, depth int) bool {
	if depth > 64 {
		return false
	}
	next, err := dec.Token()
	if err != nil {
		return false
	}
	switch next {
	case json.Delim('{'):
		seen := make(map[string]struct{})
		for dec.More() {
			token, err := dec.Token()
			key, ok := token.(string)
			if err != nil || !ok {
				return false
			}
			if _, duplicate := seen[key]; duplicate {
				return false
			}
			seen[key] = struct{}{}
			if !uniqueFields(dec, depth+1) {
				return false
			}
		}
	case json.Delim('['):
		for dec.More() {
			if !uniqueFields(dec, depth+1) {
				return false
			}
		}
	default:
		return true
	}
	_, err = dec.Token()
	return err == nil
}

func (p *protocol) frame(line []byte) any {
	if !utf8.Valid(line) || !json.Valid(line) {
		return failure(nil, -32700, "Invalid JSON")
	}
	decoder := json.NewDecoder(bytes.NewReader(line))
	decoder.UseNumber()
	if !uniqueFields(decoder, 0) {
		return failure(nil, -32600, "Duplicate key or excessive nesting")
	}
	if line[0] != '[' {
		return p.message(line, nil)
	}
	// Batching was removed in June 2025. Initialization always uses a
	// single message, so the version is known before accepting a batch.
	if p.version != "2025-03-26" {
		return failure(nil, -32600, "Batch unavailable for this protocol version")
	}
	var calls []json.RawMessage
	if json.Unmarshal(line, &calls) != nil || len(calls) == 0 || len(calls) > 32 {
		return failure(nil, -32600, "Expected a batch of 1 to 32 messages")
	}
	replies := make([]any, 0, len(calls))
	// One observation per tool/service in this batch, including at most one
	// read of the installed SSH package database and executable hashes.
	cache := make(map[callKey]rpcObject)
	for _, msg := range calls {
		if reply := p.message(msg, cache); reply != nil {
			replies = append(replies, reply)
		}
	}
	if len(replies) == 0 {
		return nil
	}
	return replies
}

func (p *protocol) message(raw json.RawMessage, cache map[callKey]rpcObject) any {
	msg := readObject(raw)
	if readString(msg["jsonrpc"]) != "2.0" {
		return failure(nil, -32600, "Expected JSON-RPC 2.0")
	}
	id, hasID := msg["id"]
	if hasID && !validID(id) {
		return failure(nil, -32600, "Expected a string or integer request ID")
	}
	method := readString(msg["method"])
	if msg["method"] != nil && (msg["result"] != nil || msg["error"] != nil) {
		return failure(nil, -32600, "A request cannot also be a response")
	}
	if method == "" {
		// This server never initiates a request. Do not answer a client's
		// response with another response.
		if hasID && msg["method"] == nil && (msg["result"] != nil || msg["error"] != nil) {
			return nil
		}
		return failure(nil, -32600, "Missing method")
	}
	params := readObject(msg["params"])
	if _, present := msg["params"]; present && params == nil {
		if !hasID {
			return nil
		}
		return failure(id, -32602, "Expected an object for params")
	}
	if !hasID {
		if method == "notifications/initialized" && p.version != "" {
			p.ready = true
		}
		return nil
	}
	switch method {
	case "initialize":
		if p.version != "" {
			return failure(id, -32600, "Session already initialized")
		}
		info := readObject(params["clientInfo"])
		version := readString(params["protocolVersion"])
		if version == "" || readString(info["name"]) == "" || readString(info["version"]) == "" || readObject(params["capabilities"]) == nil {
			return failure(id, -32602, "Expected protocolVersion, clientInfo and capabilities")
		}
		switch version {
		case "2025-03-26", "2025-06-18", latestProtocol:
			p.version = version
		default:
			p.version = latestProtocol
		}
		return success(id, rpcObject{
			"protocolVersion": p.version,
			"capabilities":    rpcObject{"tools": rpcObject{}},
			"serverInfo":      rpcObject{"name": "service-camouflage-mcp", "version": serverVersion},
		})
	case "ping":
		return success(id, rpcObject{})
	}
	if !p.ready {
		return failure(id, -32600, "Complete the MCP initialization handshake first")
	}
	switch method {
	case "tools/list":
		if _, cursor := params["cursor"]; cursor {
			return failure(id, -32602, "No additional page of tools")
		}
		return success(id, rpcObject{"tools": toolCatalog()})
	case "tools/call":
		return p.call(id, params, cache)
	default:
		return failure(id, -32601, "Method not found")
	}
}

func toolCatalog() []rpcObject {
	schema := rpcObject{
		"type": "object", "required": []string{"service"}, "additionalProperties": false,
		"properties": rpcObject{"service": rpcObject{"type": "string", "enum": []string{"http", "https", "ssh", "ftp"}}},
	}
	hints := rpcObject{"readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false}
	return []rpcObject{
		{"name": "get_service_status", "description": "Read local service observations. For SSH, distinguish observed workers, server selection and local managed client eligibility. Does not test connectivity.", "inputSchema": schema, "annotations": hints},
		{"name": "get_verification_results", "description": "Read published verification results and their scope for this service.", "inputSchema": schema, "annotations": hints},
	}
}

func (p *protocol) call(id json.RawMessage, params rawObject, cache map[callKey]rpcObject) any {
	name := readString(params["name"])
	if name != "get_service_status" && name != "get_verification_results" {
		return failure(id, -32602, "Unknown tool")
	}
	args := readObject(params["arguments"])
	service := readString(args["service"])
	switch service {
	case "http", "https", "ssh", "ftp":
	default:
		service = ""
	}
	if len(args) != 1 || service == "" {
		return success(id, rpcObject{"isError": true, "content": []rpcObject{
			{"type": "text", "text": "Supply exactly one service: http, https, ssh or ftp."},
		}})
	}
	key := callKey{name, service}
	if result, ok := cache[key]; ok {
		return success(id, result)
	}
	var report any
	if name == "get_service_status" {
		report = serviceStatus(service)
	} else {
		report = verificationResults(service)
	}
	encoded, err := json.Marshal(report)
	if err != nil {
		return failure(id, -32603, "Could not serialize the report")
	}
	result := rpcObject{"content": []rpcObject{{"type": "text", "text": string(encoded)}}}
	if p.version != "2025-03-26" {
		result["structuredContent"] = report
	}
	if cache != nil {
		cache[key] = result
	}
	return success(id, result)
}
