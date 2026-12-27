package main

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestListPodsRequest(t *testing.T) {
	tokenFile := filepath.Join(t.TempDir(), "token")
	if err := os.WriteFile(tokenFile, []byte("test-token\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var got *http.Request
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r
		w.Write([]byte("12345"))
	}))
	defer server.Close()

	wantURIs := map[string]string{
		"all-pods": "/api/v1/pods",
		"own-node": "/api/v1/pods?fieldSelector=spec.nodeName%3Dnode-1",
	}
	for mode, wantURI := range wantURIs {
		t.Run(mode, func(t *testing.T) {
			target, err := podsURL(server.URL, mode, "node-1")
			if err != nil {
				t.Fatal(err)
			}
			status, bytes, err := listPods(server.Client(), target, tokenFile)
			if err != nil {
				t.Fatal(err)
			}
			if status != "200" || bytes != 5 {
				t.Errorf("got status %s and %d bytes, want 200 and 5", status, bytes)
			}
			if got.RequestURI != wantURI {
				t.Errorf("got URI %s, want %s", got.RequestURI, wantURI)
			}
			wantHeaders := map[string]string{
				"Authorization":   "Bearer test-token",
				"Accept":          "application/json",
				"Accept-Encoding": "gzip",
			}
			for name, want := range wantHeaders {
				if value := got.Header.Get(name); value != want {
					t.Errorf("got %s %q, want %q", name, value, want)
				}
			}
		})
	}
}

func TestPodsURLRejectsBadSettings(t *testing.T) {
	for _, mode := range []string{"typo", "own-node"} {
		if _, err := podsURL("https://api.test", mode, ""); err == nil {
			t.Errorf("mode %s without a node name: want an error", mode)
		}
	}
}

func TestStatsCountPerStatus(t *testing.T) {
	var s stats
	s.add("200", 30*time.Millisecond, 1_500_000, nil)
	s.add("200", 10*time.Millisecond, 500_000, nil)
	s.add("429", 20*time.Millisecond, 0, nil)
	s.add("error", 40*time.Millisecond, 0, errors.New("refused"))

	want := "requests=4 200=2 429=1 error=1 avg_ms=25 read_mb=2.00 last_error=\"refused\""
	if got := s.flush(); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
	if got := s.flush(); got != "requests=0 avg_ms=0 read_mb=0.00" {
		t.Errorf("counters not reset: %q", got)
	}
}
