package core

import (
	"os"
	"path/filepath"
	"testing"
)

func TestHandleMergeProfilesDedupsAndMergesGroups(t *testing.T) {
	dir := t.TempDir()
	first := filepath.Join(dir, "a.yaml")
	second := filepath.Join(dir, "b.yaml")
	output := filepath.Join(dir, "merged.yaml")

	if err := os.WriteFile(first, []byte(`
proxies:
  - name: HK-1
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: secret
  - name: JP-1
    type: ss
    server: 2.2.2.2
    port: 443
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - HK-1
      - JP-1
rules:
  - MATCH,Proxy
`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(second, []byte(`
proxies:
  - name: HK-Dup
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: secret
  - name: US-1
    type: ss
    server: 3.3.3.3
    port: 443
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - HK-Dup
      - US-1
rules:
  - MATCH,Proxy
`), 0o600); err != nil {
		t.Fatal(err)
	}

	report, err := handleMergeProfiles(MergeProfilesParams{
		Output: output,
		Members: []MergeMember{
			{Prefix: "A", Path: first},
			{Prefix: "B", Path: second},
		},
	})
	if err != nil {
		t.Fatalf("handleMergeProfiles failed: %v", err)
	}
	if report.Proxies != 3 || report.Duplicates != 1 || report.Groups != 1 {
		t.Fatalf("unexpected report: %+v", report)
	}
	raw, err := readRawConfig(output)
	if err != nil {
		t.Fatalf("merged yaml invalid: %v", err)
	}
	if len(raw.Proxy) != 3 {
		t.Fatalf("expected 3 proxies, got %d", len(raw.Proxy))
	}
}

func TestHandleMergeProfilesNodesOnly(t *testing.T) {
	dir := t.TempDir()
	first := filepath.Join(dir, "a.yaml")
	output := filepath.Join(dir, "merged.yaml")
	if err := os.WriteFile(first, []byte(`
proxies:
  - name: SG-1
    type: ss
    server: 4.4.4.4
    port: 443
    cipher: aes-128-gcm
    password: secret
`), 0o600); err != nil {
		t.Fatal(err)
	}
	report, err := handleMergeProfiles(MergeProfilesParams{
		Output:    output,
		NodesOnly: true,
		Members:   []MergeMember{{Prefix: "Sub", Path: first}},
	})
	if err != nil {
		t.Fatalf("nodes-only merge failed: %v", err)
	}
	if report.Proxies != 1 || report.Groups != 1 {
		t.Fatalf("unexpected report: %+v", report)
	}
}
