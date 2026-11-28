package sshclient

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/pkg/sftp"
	"github.com/yellowdking/GravitySSH-iOS/internal/models"
)

func TestDirCacheCap64LRUEvictionAndExpiredPurge(t *testing.T) {
	s := &sessionState{
		dirCache: make(map[string]dirCacheEntry),
	}

	// Insert 64 entries: /dir-00 .. /dir-63
	for i := 0; i < maxDirCacheEntries; i++ {
		dir := fmt.Sprintf("/dir-%02d", i)
		putDirCacheIfGen(s, dir, []models.SFTPFileEntry{{Name: "f"}}, 0)
	}
	s.mu.Lock()
	if len(s.dirCache) != maxDirCacheEntries {
		s.mu.Unlock()
		t.Fatalf("expected %d cached dirs, got %d", maxDirCacheEntries, len(s.dirCache))
	}
	// Touch /dir-00 so it becomes MRU; /dir-01 becomes LRU victim.
	if _, ok := peekCacheLocked(s, "/dir-00"); !ok {
		s.mu.Unlock()
		t.Fatal("expected /dir-00 cache hit")
	}
	s.mu.Unlock()

	// Insert 16 more dirs (/dir-64 .. /dir-79) -> cap stays strictly at 64.
	for i := maxDirCacheEntries; i < maxDirCacheEntries+16; i++ {
		dir := fmt.Sprintf("/dir-%02d", i)
		putDirCacheIfGen(s, dir, []models.SFTPFileEntry{{Name: "f"}}, 0)
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.dirCache) != maxDirCacheEntries {
		t.Fatalf("dirCache exceeded cap %d: got %d", maxDirCacheEntries, len(s.dirCache))
	}
	if _, ok := s.dirCache["/dir-00"]; !ok {
		t.Fatal("expected recently accessed /dir-00 to survive LRU eviction")
	}
	if _, ok := s.dirCache["/dir-01"]; ok {
		t.Fatal("expected least-recently-used /dir-01 to be evicted")
	}
	if _, ok := s.dirCache["/dir-79"]; !ok {
		t.Fatal("expected newest /dir-79 to remain cached")
	}

	// Expired entries are purged before evicting live entries.
	stale := s.dirCache["/dir-79"]
	stale.fetchedAt = time.Now().Add(-(dirCacheTTL + time.Second))
	s.dirCache["/dir-79"] = stale
	s.mu.Unlock()

	putDirCacheIfGen(s, "/dir-fresh", []models.SFTPFileEntry{{Name: "fresh"}}, 0)

	s.mu.Lock()
	if _, ok := s.dirCache["/dir-79"]; ok {
		t.Fatal("expected expired /dir-79 to be purged")
	}
	if _, ok := s.dirCache["/dir-00"]; !ok {
		t.Fatal("expected live /dir-00 preserved when expired entry freed a slot")
	}
	if len(s.dirCache) > maxDirCacheEntries {
		t.Fatalf("dirCache exceeded cap after purge: %d", len(s.dirCache))
	}
}

func TestGetSFTPSingleFlightAndBoundedTimeout(t *testing.T) {
	cli := startMockSSHSFTPServer(t, &mFS{m: map[string]*mNode{}}, nil)

	// 1. Single-flight deduplication: 10 concurrent getSFTP calls share 1 dial.
	m := NewManager(nil, nil)
	var dialCount atomic.Int32
	gate := make(chan struct{})
	inDial := make(chan struct{}, 1)
	m.sftpDial = func(sessionID string) (*sftp.Client, error) {
		dialCount.Add(1)
		select {
		case inDial <- struct{}{}:
		default:
		}
		<-gate
		return newSFTPClient(cli)
	}
	m.sessions["s1"] = &sessionState{
		stopCh:   make(chan struct{}),
		dirCache: make(map[string]dirCacheEntry),
	}

	const workers = 10
	results := make([]*sftp.Client, workers)
	errs := make([]error, workers)
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			results[idx], errs[idx] = m.getSFTP("s1")
		}(i)
	}

	<-inDial
	// Brief wait so other goroutines join the in-flight call.
	time.Sleep(30 * time.Millisecond)
	close(gate)
	wg.Wait()

	if got := dialCount.Load(); got != 1 {
		t.Fatalf("expected single-flight SFTP init to dial once, got %d", got)
	}
	for i := 0; i < workers; i++ {
		if errs[i] != nil || results[i] == nil {
			t.Fatalf("worker %d failed: client=%v err=%v", i, results[i], errs[i])
		}
		if results[i] != results[0] {
			t.Fatalf("worker %d received distinct SFTP client instance", i)
		}
	}
	_ = results[0].Close()

	// 2. Bounded timeout on stalled SFTP subsystem init.
	prevTimeout := sftpInitTimeout
	sftpInitTimeout = 150 * time.Millisecond
	t.Cleanup(func() { sftpInitTimeout = prevTimeout })

	stallCli, _, _ := startStallingSSHServer(t, false, true, false, nil, nil)
	m2 := NewManager(nil, nil)
	m2.sessions["s-stall"] = &sessionState{
		dialRes:  &DialResult{Client: stallCli},
		stopCh:   make(chan struct{}),
		dirCache: make(map[string]dirCacheEntry),
	}

	start := time.Now()
	var wg2 sync.WaitGroup
	errCh := make(chan error, 4)
	for i := 0; i < 4; i++ {
		wg2.Add(1)
		go func() {
			defer wg2.Done()
			_, err := m2.getSFTP("s-stall")
			errCh <- err
		}()
	}
	wg2.Wait()
	close(errCh)
	elapsed := time.Since(start)
	if elapsed > 2*time.Second {
		t.Fatalf("timed single-flight SFTP init hung for %v", elapsed)
	}
	for err := range errCh {
		if !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("expected DeadlineExceeded from stalled SFTP init, got: %v", err)
		}
	}
	m2.sessions["s-stall"].mu.Lock()
	stillInFlight := m2.sessions["s-stall"].sftpInit != nil
	m2.sessions["s-stall"].mu.Unlock()
	if stillInFlight {
		t.Fatal("expected sftpInit flight to be cleared after timeout")
	}
}

func TestBoundedBufferAndRunSSHExecOutputCap(t *testing.T) {
	headBuf := newBoundedBuffer(16, false)
	for _, chunk := range []string{"0123456789", "abcdefghij", "KLMNOPQRST"} {
		n, err := headBuf.Write([]byte(chunk))
		if err != nil || n != len(chunk) {
			t.Fatalf("headBuf.Write(%q) = (%d, %v)", chunk, n, err)
		}
	}
	if got := headBuf.String(); got != "0123456789abcdef" {
		t.Fatalf("headBuf mismatch: got %q", got)
	}

	tailBuf := newBoundedBuffer(10, true)
	for _, chunk := range []string{"012345", "6789abc", "DEF"} {
		n, err := tailBuf.Write([]byte(chunk))
		if err != nil || n != len(chunk) {
			t.Fatalf("tailBuf.Write(%q) = (%d, %v)", chunk, n, err)
		}
	}
	if got := tailBuf.String(); got != "6789abcDEF" {
		t.Fatalf("tailBuf mismatch: got %q", got)
	}

	// End-to-end runSSHExec capping >256 KiB remote output cleanly.
	bigOut := strings.Repeat("X", maxSSHExecOutputBytes+128*1024) + "TAIL_MARKER"
	cli := startMockSSHSFTPServer(t, &mFS{m: map[string]*mNode{}}, func(cmd string) (string, uint32) {
		return bigOut, 0
	})
	outCombined, err := runSSHExec(context.Background(), cli, "noisy-cmd", 5*time.Second, true)
	if err != nil {
		t.Fatalf("runSSHExec combined failed: %v", err)
	}
	if len(outCombined) != maxSSHExecOutputBytes {
		t.Fatalf("expected combined output capped at %d bytes, got %d", maxSSHExecOutputBytes, len(outCombined))
	}
	if !strings.HasSuffix(string(outCombined), "TAIL_MARKER") {
		t.Fatal("expected combined bounded output to retain tail marker")
	}

	outHead, err := runSSHExec(context.Background(), cli, "noisy-cmd", 5*time.Second, false)
	if err != nil {
		t.Fatalf("runSSHExec stdout failed: %v", err)
	}
	if len(outHead) != maxSSHExecOutputBytes {
		t.Fatalf("expected stdout capped at %d bytes, got %d", maxSSHExecOutputBytes, len(outHead))
	}
}

type bufWriteCloser struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *bufWriteCloser) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}
func (b *bufWriteCloser) Close() error { return nil }

func TestWriteInputReleasesWriteMuBeforeOnCommand(t *testing.T) {
	m := NewManager(nil, nil)
	stdin := &bufWriteCloser{}
	var nestedErr error
	callbackDone := make(chan struct{})

	sess := &sessionState{
		stdin: stdin,
	}
	sess.recorder = NewCommandRecorder(func(cmd string) {
		if cmd == "echo first" {
			// Re-entering WriteInput inside onCommand would deadlock if writeMu were still held.
			nestedErr = m.WriteInput("s1", "nested")
			close(callbackDone)
		}
	})
	m.sessions["s1"] = sess

	done := make(chan error, 1)
	go func() {
		done <- m.WriteInput("s1", "echo first\r")
	}()

	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("WriteInput failed: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("WriteInput deadlocked: writeMu was held across onCommand callback")
	}
	<-callbackDone
	if nestedErr != nil {
		t.Fatalf("re-entrant WriteInput from onCommand failed: %v", nestedErr)
	}
	stdin.mu.Lock()
	got := stdin.buf.String()
	stdin.mu.Unlock()
	if got != "echo first\rnested" {
		t.Fatalf("unexpected stdin stream: %q", got)
	}
}

