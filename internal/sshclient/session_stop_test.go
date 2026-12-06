package sshclient

import (
	"bytes"
	"io"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/pkg/sftp"
)

type noopWriteCloser struct {
	mu      sync.Mutex
	written int
	onChunk func(total int)
}

func (w *noopWriteCloser) Write(p []byte) (int, error) {
	w.mu.Lock()
	w.written += len(p)
	total := w.written
	cb := w.onChunk
	w.mu.Unlock()
	if cb != nil {
		cb(total)
	}
	return len(p), nil
}

func (w *noopWriteCloser) Close() error { return nil }

func TestSessionExecContextCancelsImmediatelyOnStopCh(t *testing.T) {
	mgr := NewManager(nil, nil)
	stopCh := make(chan struct{})
	mgr.mu.Lock()
	mgr.sessions["sess-exec"] = &sessionState{stopCh: stopCh}
	mgr.mu.Unlock()

	ctx, cancel := mgr.sessionExecContext("sess-exec", 30*time.Second)
	defer cancel()

	select {
	case <-ctx.Done():
		t.Fatal("ctx should not be cancelled before stopCh closes")
	default:
	}

	close(stopCh)
	select {
	case <-ctx.Done():
	case <-time.After(500 * time.Millisecond):
		t.Fatal("expected sessionExecContext to cancel immediately when stopCh closes")
	}
	// Double cancel must be safe (idempotent sync.Once).
	cancel()
	cancel()
}

func TestWriteInputAbortsLargePasteImmediatelyOnStopCh(t *testing.T) {
	mgr := NewManager(nil, nil)
	stopCh := make(chan struct{})
	var closeOnce sync.Once
	sink := &noopWriteCloser{
		onChunk: func(total int) {
			if total >= writeChunkSize {
				closeOnce.Do(func() { close(stopCh) })
			}
		},
	}
	mgr.mu.Lock()
	mgr.sessions["sess-paste"] = &sessionState{
		stdin:  sink,
		stopCh: stopCh,
	}
	mgr.mu.Unlock()

	// 256 KiB payload would take ~1.25s if sleeping 5ms across all 256 chunks.
	bigPaste := strings.Repeat("A", 256*writeChunkSize)
	start := time.Now()
	err := mgr.WriteInput("sess-paste", bigPaste)
	elapsed := time.Since(start)
	if err == nil {
		t.Fatal("expected WriteInput to return error when stopCh closes mid-paste")
	}
	if elapsed > 250*time.Millisecond {
		t.Fatalf("expected immediate paste abort on stopCh close, took %v", elapsed)
	}
	if bytes.Repeat([]byte("A"), sink.written) == nil || sink.written >= len(bigPaste) {
		t.Fatalf("expected partial write before abort, wrote %d / %d", sink.written, len(bigPaste))
	}
}

type testBidirectionalPipeCloser struct {
	io.Writer
	onClose func()
}

func (p testBidirectionalPipeCloser) Close() error {
	if p.onClose != nil {
		p.onClose()
	}
	return nil
}

func newClosableTestSFTPClient(t *testing.T, fs *memRWFS) *sftp.Client {
	t.Helper()
	c2sR, c2sW := io.Pipe()
	s2cR, s2cW := io.Pipe()
	srv := sftp.NewRequestServer(rwPipe{c2sR, s2cW}, sftp.Handlers{FileGet: fs, FilePut: fs, FileCmd: fs, FileList: fs})
	go func() {
		_ = srv.Serve()
		_ = s2cW.Close()
	}()
	var once sync.Once
	wc := testBidirectionalPipeCloser{
		Writer: c2sW,
		onClose: func() {
			once.Do(func() {
				_ = c2sW.Close()
				_ = srv.Close()
				_ = s2cW.Close()
			})
		},
	}
	cli, err := sftp.NewClientPipe(s2cR, wc)
	if err != nil {
		wc.Close()
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = cli.Close() })
	return cli
}

func TestPerSessionBgWgConcurrentResumeWarmupAndCloseAll(t *testing.T) {
	fs := &memRWFS{nodes: map[string]*memRWNode{
		"/":      {name: "/", mode: os.ModeDir | 0o755},
		"/hello": {name: "hello", mode: 0o644, data: []byte("ok")},
	}}

	for iter := 0; iter < 40; iter++ {
		sftpCli := newClosableTestSFTPClient(t, fs)
		mgr := NewManager(nil, nil)
		mgr.SetSuspended(true)
		sid := "sess-race"
		mgr.mu.Lock()
		mgr.sessions[sid] = &sessionState{
			sftpClient: sftpCli,
			stopCh:     make(chan struct{}),
			dirCache:   make(map[string]dirCacheEntry),
		}
		mgr.mu.Unlock()

		var wg sync.WaitGroup
		wg.Add(3)
		go func() {
			defer wg.Done()
			mgr.SetSuspended(false)
		}()
		go func() {
			defer wg.Done()
			_ = mgr.PeekCachedDirEntries(sid, "/")
		}()
		go func(i int) {
			defer wg.Done()
			if i%2 == 0 {
				mgr.CloseAll()
			} else {
				mgr.Disconnect(sid)
			}
		}(iter)
		wg.Wait()
	}
}
