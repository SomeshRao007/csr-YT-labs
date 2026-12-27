package main

import (
	"cmp"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"io"
	"log"
	"maps"
	"net"
	"net/http"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	serviceAccountDir = "/var/run/secrets/kubernetes.io/serviceaccount"
	requestTimeout    = 60 * time.Second
	reportInterval    = 10 * time.Second
)

type stats struct {
	mu       sync.Mutex
	requests int
	statuses map[string]int
	elapsed  time.Duration
	bytes    int64
	lastErr  error
}

func (s *stats) add(status string, elapsed time.Duration, bytes int64, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.statuses == nil {
		s.statuses = map[string]int{}
	}
	s.requests++
	s.statuses[status]++
	s.elapsed += elapsed
	s.bytes += bytes
	if err != nil {
		s.lastErr = err
	}
}

func (s *stats) flush() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	line := fmt.Sprintf("requests=%d", s.requests)
	for _, status := range slices.Sorted(maps.Keys(s.statuses)) {
		line += fmt.Sprintf(" %s=%d", status, s.statuses[status])
	}
	average := s.elapsed.Milliseconds() / int64(max(s.requests, 1))
	line += fmt.Sprintf(" avg_ms=%d read_mb=%.2f", average, float64(s.bytes)/1e6)
	if s.lastErr != nil {
		line += fmt.Sprintf(" last_error=%q", s.lastErr)
	}
	s.requests, s.statuses, s.elapsed, s.bytes, s.lastErr = 0, nil, 0, 0, nil
	return line
}

func podsURL(server, mode, node string) (string, error) {
	all := server + "/api/v1/pods"
	switch {
	case mode == "all-pods":
		return all, nil
	case mode == "own-node" && node != "":
		return all + "?" + url.Values{"fieldSelector": {"spec.nodeName=" + node}}.Encode(), nil
	case mode == "own-node":
		return "", fmt.Errorf("MODE own-node needs NODE_NAME")
	}
	return "", fmt.Errorf("MODE must be all-pods or own-node, got %q", mode)
}

func newClient(roots *x509.CertPool) *http.Client {
	return &http.Client{
		Timeout: requestTimeout,
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{RootCAs: roots},
			// Go turns HTTP/2 off when TLSClientConfig is set.
			ForceAttemptHTTP2: true,
		},
	}
}

func listPods(client *http.Client, target, tokenFile string) (status string, bytes int64, err error) {
	// Kubernetes rotates the token, so read it every time.
	token, err := os.ReadFile(tokenFile)
	if err != nil {
		return "error", 0, err
	}
	req, err := http.NewRequest(http.MethodGet, target, nil)
	if err != nil {
		return "error", 0, err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(token)))
	req.Header.Set("Accept", "application/json")
	// Setting this by hand stops Go from unpacking the reply.
	req.Header.Set("Accept-Encoding", "gzip")

	resp, err := client.Do(req)
	if err != nil {
		return "error", 0, err
	}
	defer resp.Body.Close()
	bytes, err = io.Copy(io.Discard, resp.Body)
	if err != nil {
		return "error", bytes, err
	}
	return strconv.Itoa(resp.StatusCode), bytes, nil
}

func main() {
	callers, err := strconv.Atoi(cmp.Or(os.Getenv("CALLERS"), "1"))
	if err != nil || callers < 1 {
		log.Fatalf("CALLERS must be a whole number of 1 or more, got %q", os.Getenv("CALLERS"))
	}
	interval, err := time.ParseDuration(cmp.Or(os.Getenv("INTERVAL"), "1s"))
	if err != nil || interval < 0 {
		log.Fatalf("INTERVAL must be a duration like 500ms or 1s, got %q", os.Getenv("INTERVAL"))
	}
	host, port := os.Getenv("KUBERNETES_SERVICE_HOST"), os.Getenv("KUBERNETES_SERVICE_PORT")
	if host == "" || port == "" {
		log.Fatal("KUBERNETES_SERVICE_HOST and KUBERNETES_SERVICE_PORT must be set")
	}
	mode := cmp.Or(os.Getenv("MODE"), "all-pods")
	target, err := podsURL("https://"+net.JoinHostPort(host, port), mode, os.Getenv("NODE_NAME"))
	if err != nil {
		log.Fatal(err)
	}
	ca, err := os.ReadFile(serviceAccountDir + "/ca.crt")
	if err != nil {
		log.Fatalf("cannot read the cluster CA: %v", err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(ca) {
		log.Fatal("the cluster CA file has no valid certificate")
	}

	log.Printf("start mode=%s callers=%d interval=%s", mode, callers, interval)
	var totals stats
	for range callers {
		// One client per caller gives each its own connection.
		client := newClient(roots)
		go func() {
			for {
				start := time.Now()
				status, bytes, err := listPods(client, target, serviceAccountDir+"/token")
				totals.add(status, time.Since(start), bytes, err)
				time.Sleep(interval)
			}
		}()
	}
	for range time.Tick(reportInterval) {
		log.Print(totals.flush())
	}
}
