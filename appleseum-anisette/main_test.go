package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"testing"
)

func TestRinfoParsingAndEnvelope(t *testing.T) {
	if got := parseRinfoJSON(json.RawMessage(`"50660608"`)); got != "50660608" {
		t.Fatalf("string rinfo = %q", got)
	}
	if got := parseRinfoJSON(json.RawMessage(`17106176`)); got != "17106176" {
		t.Fatalf("int rinfo = %q", got)
	}
	if got := parseRinfoJSON(json.RawMessage(`null`)); got != "" {
		t.Fatalf("null rinfo = %q", got)
	}
	if got := parseRinfoJSON(json.RawMessage(`"not-a-number"`)); got != "" {
		t.Fatalf("bad rinfo = %q", got)
	}

	raw := []byte("IDM1fake-idms-record-bytes")
	wrapped := wrapAdiPB(raw, "17106176")
	rinfo, unwrapped := unwrapAdiPB(wrapped)
	if rinfo != "17106176" || !bytes.Equal(unwrapped, raw) {
		t.Fatalf("envelope round-trip mismatch: rinfo=%q len=%d", rinfo, len(unwrapped))
	}

	// Legacy raw blob compatibility
	rinfo2, unwrapped2 := unwrapAdiPB(raw)
	if rinfo2 != "" || !bytes.Equal(unwrapped2, raw) {
		t.Fatalf("legacy unwrap mismatch: rinfo=%q", rinfo2)
	}

	// Resolution priority: env > embedded > observed > default
	t.Setenv("ANISETTE_RINFO", "")
	rinfoMu.Lock()
	lastKnownRinfo = ""
	rinfoMu.Unlock()
	if got := resolveRinfo(""); got != defaultRinfo {
		t.Fatalf("default fallback = %q", got)
	}
	recordObservedRinfo("99112233")
	if got := resolveRinfo(""); got != "99112233" {
		t.Fatalf("observed fallback = %q", got)
	}
	if got := resolveRinfo("17106176"); got != "17106176" {
		t.Fatalf("embedded priority = %q", got)
	}
	t.Setenv("ANISETTE_RINFO", "12345678")
	if got := resolveRinfo("17106176"); got != "12345678" {
		t.Fatalf("env override = %q", got)
	}
	t.Setenv("ANISETTE_RINFO", "")

	// Capture from GSA XML plist response
	plistBody := []byte(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Response</key><dict><key>X-Apple-I-MD-RINFO</key><integer>50660609</integer></dict></dict></plist>`)
	captureRinfoFromGSAResponse(http.Header{}, plistBody)
	if got := resolveRinfo(""); got != "50660609" {
		t.Fatalf("plist GSA capture = %q", got)
	}

	// Capture from GSA HTTP response header
	hdr := http.Header{}
	hdr.Set("X-Apple-I-MD-RINFO", "50660610")
	captureRinfoFromGSAResponse(hdr, nil)
	if got := resolveRinfo(""); got != "50660610" {
		t.Fatalf("header GSA capture = %q", got)
	}
}

func TestFormatUUID(t *testing.T) {
	var b [16]byte
	for i := range b {
		b[i] = byte(i)
	}
	want := "00010203-0405-0607-0809-0A0B0C0D0E0F"
	if got := formatUUID(b); got != want {
		t.Fatalf("formatUUID = %q, want %q", got, want)
	}
}
