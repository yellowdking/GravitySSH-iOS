package sshclient

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshkey"
	"golang.org/x/crypto/ssh"
)

type termDataSink struct {
	mu     sync.Mutex
	events [][]byte
}

func (s *termDataSink) Emit(eventName string, data ...any) {
	if eventName != "terminal:data" || len(data) != 1 {
		return
	}
	m, ok := data[0].(map[string]string)
	if !ok {
		return
	}
	dec, err := base64.StdEncoding.DecodeString(m["data"])
	if err != nil {
		return
	}
	s.mu.Lock()
	s.events = append(s.events, dec)
	s.mu.Unlock()
}

func TestPumpOutputCoalescingPreservesExactBytes(t *testing.T) {
	prevWin := pumpBatchWindow
	pumpBatchWindow = 15 * time.Millisecond
	t.Cleanup(func() { pumpBatchWindow = prevWin })

	sink := &termDataSink{}
	m := NewManager(nil, sink)
	pr, pw := io.Pipe()

	var want bytes.Buffer
	pumpDone := make(chan struct{})
	go func() {
		defer close(pumpDone)
		m.pumpOutput("s1", pr, nil)
	}()

	// Write 120 small chunks back-to-back to simulate a terminal flood.
	for i := 0; i < 120; i++ {
		line := fmt.Sprintf("line-%03d: output flood payload\n", i)
		want.WriteString(line)
		if _, err := pw.Write([]byte(line)); err != nil {
			t.Fatalf("pipe write %d failed: %v", i, err)
		}
	}
	_ = pw.Close()

	select {
	case <-pumpDone:
	case <-time.After(3 * time.Second):
		t.Fatal("pumpOutput did not exit after EOF")
	}

	sink.mu.Lock()
	eventCount := len(sink.events)
	var got bytes.Buffer
	for _, ev := range sink.events {
		got.Write(ev)
	}
	sink.mu.Unlock()

	if !bytes.Equal(got.Bytes(), want.Bytes()) {
		t.Fatalf("coalesced output mismatch: got %d bytes, want %d bytes", got.Len(), want.Len())
	}
	if eventCount >= 100 {
		t.Fatalf("expected pumpOutput to coalesce 120 burst chunks into far fewer events, got %d events", eventCount)
	}
}

type transferCaptureSink struct {
	mu     sync.Mutex
	events []models.TransferProgress
}

func (s *transferCaptureSink) Emit(eventName string, data ...any) {
	if eventName == "sftp:progress" && len(data) == 1 {
		if p, ok := data[0].(models.TransferProgress); ok {
			s.mu.Lock()
			s.events = append(s.events, p)
			s.mu.Unlock()
		}
	}
}

func TestSFTPDownloadPackedGzipStreamAndLiveProgress(t *testing.T) {
	// Build a real gzipped tar stream containing two files.
	var gzBuf bytes.Buffer
	gzw := gzip.NewWriter(&gzBuf)
	tw := tar.NewWriter(gzw)
	data1 := bytes.Repeat([]byte("A"), 48*1024)
	data2 := bytes.Repeat([]byte("B"), 48*1024)
	_ = tw.WriteHeader(&tar.Header{Name: "app/", Typeflag: tar.TypeDir, Mode: 0o755})
	_ = tw.WriteHeader(&tar.Header{Name: "app/part1.bin", Typeflag: tar.TypeReg, Size: int64(len(data1)), Mode: 0o644})
	_, _ = tw.Write(data1)
	_ = tw.WriteHeader(&tar.Header{Name: "app/part2.bin", Typeflag: tar.TypeReg, Size: int64(len(data2)), Mode: 0o644})
	_, _ = tw.Write(data2)
	_ = tw.Close()
	_ = gzw.Close()
	payload := gzBuf.Bytes()

	// Start a custom SSH exec server that streams the gzipped tar in two chunks
	// separated by 120ms so live indeterminate progress events are emitted.
	hostPEM, _, err := sshkey.GenerateKeyPair("ed25519", "pack-host", "")
	if err != nil {
		t.Fatal(err)
	}
	hostSigner, err := ssh.ParsePrivateKey([]byte(hostPEM))
	if err != nil {
		t.Fatal(err)
	}
	scfg := &ssh.ServerConfig{NoClientAuth: true}
	scfg.AddHostKey(hostSigner)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	var sawGzipCmd atomic.Bool
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(nc net.Conn) {
				defer nc.Close()
				sc, chs, reqs, err := ssh.NewServerConn(nc, scfg)
				if err != nil {
					return
				}
				defer sc.Close()
				go ssh.DiscardRequests(reqs)
				for chReq := range chs {
					ch, cr, err := chReq.Accept()
					if err != nil {
						return
					}
					go func(ch ssh.Channel, cr <-chan *ssh.Request) {
						defer ch.Close()
						for r := range cr {
							if r.Type == "exec" {
								if len(r.Payload) >= 4 && strings.Contains(string(r.Payload[4:]), "tar -czf -") {
									sawGzipCmd.Store(true)
								}
								_ = r.Reply(true, nil)
								mid := len(payload) / 2
								_, _ = ch.Write(payload[:mid])
								time.Sleep(130 * time.Millisecond)
								_, _ = ch.Write(payload[mid:])
								_, _ = ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{0}))
								return
							}
							if r.WantReply {
								_ = r.Reply(false, nil)
							}
						}
					}(ch, cr)
				}
			}(c)
		}
	}()

	cli, err := ssh.Dial("tcp", ln.Addr().String(), &ssh.ClientConfig{
		User:            "u",
		HostKeyCallback: ssh.InsecureIgnoreHostKey(),
		Timeout:         5 * time.Second,
	})
	if err != nil {
		t.Fatalf("ssh.Dial failed: %v", err)
	}
	defer cli.Close()

	sink := &transferCaptureSink{}
	m := NewManager(nil, sink)
	m.sessions["s-pack"] = &sessionState{
		dialRes:  &DialResult{Client: cli},
		stopCh:   make(chan struct{}),
		dirCache: make(map[string]dirCacheEntry),
	}

	dest := t.TempDir()
	n, err := m.SFTPDownloadPacked("s-pack", "/srv/app", dest)
	if err != nil {
		t.Fatalf("SFTPDownloadPacked failed: %v", err)
	}
	if n != 2 {
		t.Fatalf("expected 2 unpacked files, got %d", n)
	}
	if !sawGzipCmd.Load() {
		t.Fatal("expected SFTPDownloadPacked to execute gzip-compressed tar -czf - command")
	}

	got1, err := os.ReadFile(filepath.Join(dest, "app", "part1.bin"))
	if err != nil || !bytes.Equal(got1, data1) {
		t.Fatalf("part1 mismatch: len=%d err=%v", len(got1), err)
	}
	got2, err := os.ReadFile(filepath.Join(dest, "app", "part2.bin"))
	if err != nil || !bytes.Equal(got2, data2) {
		t.Fatalf("part2 mismatch: len=%d err=%v", len(got2), err)
	}

	sink.mu.Lock()
	events := append([]models.TransferProgress(nil), sink.events...)
	sink.mu.Unlock()
	if len(events) < 3 {
		t.Fatalf("expected initial, live running, and done sftp:progress events, got %d: %+v", len(events), events)
	}
	if events[0].Status != "running" {
		t.Fatalf("expected first progress event status=running, got %+v", events[0])
	}
	hasLiveRunning := false
	for _, ev := range events[1 : len(events)-1] {
		if ev.Status == "running" && ev.Transferred > 0 {
			hasLiveRunning = true
			break
		}
	}
	if !hasLiveRunning {
		t.Fatalf("expected live intermediate running sftp:progress update with Transferred>0, got %+v", events)
	}
	last := events[len(events)-1]
	wantTotal := int64(len(data1) + len(data2))
	if last.Status != "done" || last.Percent != 100 || last.Transferred != wantTotal || last.Total != wantTotal {
		t.Fatalf("unexpected final transfer progress: %+v (want total=%d)", last, wantTotal)
	}
}
