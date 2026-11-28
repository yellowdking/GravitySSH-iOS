package sshclient

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

)

type failingReaderAt struct {
	data []byte
}

func (f *failingReaderAt) ReadAt(p []byte, off int64) (int, error) {
	if off == 0 && len(p) > 0 {
		n := copy(p, f.data[:min(len(p), 16)])
		return n, nil
	}
	return 0, errors.New("simulated read error")
}

func TestSFTPDownloadCleanupOnErrorAndOpenFileEvent(t *testing.T) {
	fs := &memRWFS{
		nodes: map[string]*memRWNode{
			"/":          {name: "/", mode: os.ModeDir | 0o755},
			"/large.bin": {name: "large.bin", mode: 0o644, data: bytes.Repeat([]byte("A"), 128*1024)},
		},
		failMidRead: true,
	}
	cli := newPipeConcurrentSFTPClient(t, fs)

	sink := &captureSink{}
	m := NewManager(nil, sink)
	m.sessions["s1"] = &sessionState{sftpClient: cli, stopCh: make(chan struct{}), dirCache: map[string]dirCacheEntry{}}

	tmpDir := t.TempDir()
	// 1. OpenFile failure (target is an existing directory) must emit an error event.
	existingDir := filepath.Join(tmpDir, "already-a-dir")
	if err := os.MkdirAll(existingDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := m.SFTPDownload("s1", "/large.bin", existingDir); err == nil {
		t.Fatal("expected error when downloading to directory path")
	}
	sink.mu.Lock()
	gotOpenErrEvent := len(sink.events) > 0 && sink.events[len(sink.events)-1].Status == "error"
	sink.mu.Unlock()
	if !gotOpenErrEvent {
		t.Fatal("expected sftp:progress error event on os.OpenFile failure")
	}

	// 2. Mid-transfer read failure must remove the truncated local file.
	partialPath := filepath.Join(tmpDir, "partial.bin")
	if err := m.SFTPDownload("s1", "/large.bin", partialPath); err == nil {
		t.Fatal("expected mid-transfer download error")
	}
	if _, statErr := os.Stat(partialPath); !os.IsNotExist(statErr) {
		t.Fatalf("expected truncated file %q to be removed on failure, statErr=%v", partialPath, statErr)
	}

	// 3. Existing local file must NOT be truncated or deleted when mid-transfer download fails.
	existingFile := filepath.Join(tmpDir, "keep-me.bin")
	if err := os.WriteFile(existingFile, []byte("existing-precious-data"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := m.SFTPDownload("s1", "/large.bin", existingFile); err == nil {
		t.Fatal("expected mid-transfer download error over existing file")
	}
	keptBytes, readErr := os.ReadFile(existingFile)
	if readErr != nil || string(keptBytes) != "existing-precious-data" {
		t.Fatalf("expected existing local file preserved on failed SFTPDownload, got %q err=%v", string(keptBytes), readErr)
	}
}

func TestSFTPUploadAtomicPreservesExistingAndInvalidatesCacheOnError(t *testing.T) {
	fs := &memRWFS{
		nodes: map[string]*memRWNode{
			"/":             {name: "/", mode: os.ModeDir | 0o755},
			"/dir":          {name: "dir", mode: os.ModeDir | 0o755},
			"/dir/app.conf": {name: "app.conf", mode: 0o600, data: []byte("original-good-data")},
		},
		failMidWrite: true,
	}
	cli := newPipeConcurrentSFTPClient(t, fs)
	sink := &captureSink{}
	m := NewManager(nil, sink)
	sess := &sessionState{
		sftpClient: cli,
		stopCh:     make(chan struct{}),
		dirCache:   map[string]dirCacheEntry{"/dir": {fetchedAt: time.Now()}},
	}
	m.sessions["s1"] = sess

	localFile := filepath.Join(t.TempDir(), "app.conf")
	if err := os.WriteFile(localFile, bytes.Repeat([]byte("NEW-DATA-"), 1024), 0o644); err != nil {
		t.Fatal(err)
	}

	if err := m.SFTPUpload("s1", localFile, "/dir"); err == nil {
		t.Fatal("expected mid-upload write error")
	}

	fs.mu.Lock()
	orig := string(fs.nodes["/dir/app.conf"].data)
	leftoverTmp := ""
	for k := range fs.nodes {
		if strings.Contains(k, ".gssh-tmp-") {
			leftoverTmp = k
		}
	}
	fs.mu.Unlock()

	if orig != "original-good-data" {
		t.Fatalf("expected existing target preserved on failed atomic upload, got %q", orig)
	}
	if leftoverTmp != "" {
		t.Fatalf("expected failed upload temp file cleaned up, found %q", leftoverTmp)
	}
	sess.mu.Lock()
	_, stillCached := sess.dirCache["/dir"]
	sess.mu.Unlock()
	if stillCached {
		t.Fatal("expected dirCache for /dir to be invalidated even on upload error")
	}

	// Verify rename-failure fallback works cleanly without leaving temp files.
	fs.mu.Lock()
	fs.failMidWrite = false
	fs.failRename = true
	fs.mu.Unlock()
	if err := m.SFTPUpload("s1", localFile, "/dir"); err != nil {
		t.Fatalf("expected in-place fallback upload to succeed when rename fails: %v", err)
	}
	fs.mu.Lock()
	gotFallback := string(fs.nodes["/dir/app.conf"].data)
	for k := range fs.nodes {
		if strings.Contains(k, ".gssh-tmp-") {
			t.Fatalf("leftover temp file after rename fallback: %q", k)
		}
	}
	fs.mu.Unlock()
	if !strings.HasPrefix(gotFallback, "NEW-DATA-") {
		t.Fatalf("unexpected fallback upload data: %q", gotFallback[:min(len(gotFallback), 32)])
	}
}

func TestSFTPWriteTextFilePreservesSymlink(t *testing.T) {
	fs := &memRWFS{
		nodes: map[string]*memRWNode{
			"/":                       {name: "/", mode: os.ModeDir | 0o755},
			"/sites-available":        {name: "sites-available", mode: os.ModeDir | 0o755},
			"/sites-enabled":          {name: "sites-enabled", mode: os.ModeDir | 0o755},
			"/sites-available/site":   {name: "site", mode: 0o640, data: []byte("old-v1\n")},
			"/sites-enabled/site":     {name: "site", mode: os.ModeSymlink | 0o777, target: "/sites-available/site"},
		},
		resolveRealPath: true,
	}
	cli := newPipeConcurrentSFTPClient(t, fs)
	m := NewManager(nil, nil)
	sess := &sessionState{
		sftpClient: cli,
		stopCh:     make(chan struct{}),
		dirCache: map[string]dirCacheEntry{
			"/sites-enabled":   {fetchedAt: time.Now()},
			"/sites-available": {fetchedAt: time.Now()},
		},
	}
	m.sessions["s1"] = sess

	// 1. Server resolves RealPath -> atomically updates target and keeps symlink intact.
	if err := m.SFTPWriteTextFile("s1", "/sites-enabled/site", "new-v2\n"); err != nil {
		t.Fatalf("SFTPWriteTextFile via symlink failed: %v", err)
	}
	fs.mu.Lock()
	linkNode := fs.nodes["/sites-enabled/site"]
	targetNode := fs.nodes["/sites-available/site"]
	fs.mu.Unlock()
	if linkNode == nil || linkNode.mode&os.ModeSymlink == 0 {
		t.Fatalf("expected symlink to be preserved, got %+v", linkNode)
	}
	if targetNode == nil || string(targetNode.data) != "new-v2\n" || targetNode.mode.Perm() != 0o640 {
		t.Fatalf("expected symlink target updated with mode 0640, got %+v", targetNode)
	}
	sess.mu.Lock()
	_, cachedEnabled := sess.dirCache["/sites-enabled"]
	_, cachedAvail := sess.dirCache["/sites-available"]
	sess.mu.Unlock()
	if cachedEnabled || cachedAvail {
		t.Fatal("expected both symlink dir and target dir caches to be invalidated")
	}

	// 2. Server does NOT resolve RealPath -> must NOT rename over symlink; writes in-place through link.
	fs.mu.Lock()
	fs.resolveRealPath = false
	fs.mu.Unlock()
	if err := m.SFTPWriteTextFile("s1", "/sites-enabled/site", "new-v3\n"); err != nil {
		t.Fatalf("SFTPWriteTextFile via unresolved symlink failed: %v", err)
	}
	fs.mu.Lock()
	linkNode2 := fs.nodes["/sites-enabled/site"]
	targetNode2 := fs.nodes["/sites-available/site"]
	fs.mu.Unlock()
	if linkNode2 == nil || linkNode2.mode&os.ModeSymlink == 0 {
		t.Fatalf("expected symlink to remain a symlink when RealPath returns unchanged path, got %+v", linkNode2)
	}
	if targetNode2 == nil || string(targetNode2.data) != "new-v3\n" {
		t.Fatalf("expected in-place write to follow symlink to target, got %+v", targetNode2)
	}
}
