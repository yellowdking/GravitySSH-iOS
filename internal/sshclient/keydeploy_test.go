package sshclient

import (
	"bytes"
	"context"
	"encoding/binary"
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
	"github.com/yellowdking/GravitySSH-iOS/internal/vault"
	"golang.org/x/crypto/ssh"
)

type testNoopProtector struct{}

func (testNoopProtector) Protect(p []byte) ([]byte, error)   { return append([]byte(nil), p...), nil }
func (testNoopProtector) Unprotect(c []byte) ([]byte, error) { return append([]byte(nil), c...), nil }
func (testNoopProtector) EngineName() string                 { return "test-noop" }
func (testNoopProtector) IsMachineBound() bool               { return false }
func (testNoopProtector) IsUserBound() bool                  { return false }

func TestSanitizeAuthorizedPublicKey(t *testing.T) {
	_, edInfo, err := sshkey.GenerateKeyPair("ed25519", "alice@laptop", "")
	if err != nil {
		t.Fatalf("gen ed25519: %v", err)
	}
	edPub, _, _, _, err := ssh.ParseAuthorizedKey([]byte(edInfo.PublicKey))
	if err != nil {
		t.Fatalf("parse ed25519 pubkey: %v", err)
	}
	edClean := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(edPub)))

	got, err := sanitizeAuthorizedPublicKey("  " + edClean + " alice@laptop  ")
	if err != nil {
		t.Fatalf("expected valid key with comment to succeed, got: %v", err)
	}
	if got != edClean {
		t.Fatalf("expected clean %q, got %q", edClean, got)
	}

	badInputs := []string{
		"",
		"   ",
		edClean + "\n" + edClean,
		edClean + "\r",
		edClean + "\x00",
		`command="id",no-pty ` + edClean,
		`from="10.0.0.1" ` + edClean,
		`-f /etc/passwd`,
		edClean + " comment\nsecond-line",
		"ssh-ed25519 NOT_VALID_BASE64!!!",
	}
	for _, bad := range badInputs {
		if res, err := sanitizeAuthorizedPublicKey(bad); err == nil {
			t.Fatalf("expected %q to be rejected, but got %q", bad, res)
		}
	}
}

func TestBuildKeyDeployCommandHardening(t *testing.T) {
	_, edInfo, err := sshkey.GenerateKeyPair("ed25519", "test", "")
	if err != nil {
		t.Fatal(err)
	}
	edPub, _, _, _, err := ssh.ParseAuthorizedKey([]byte(edInfo.PublicKey))
	if err != nil {
		t.Fatal(err)
	}
	cleanKey := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(edPub)))
	cmd := buildKeyDeployCommand(cleanKey)

	for _, want := range []string{
		"env LC_ALL=C sh -c ",
		"umask 077",
		"chmod go-w --",
		"chmod 700 --",
		"chmod 600 --",
		"grep -qxF --",
		"tail -c 1",
		"mv -f --",
		"flock -n 9",
		"restorecon",
		cleanKey,
	} {
		if !strings.Contains(cmd, want) {
			t.Fatalf("expected deploy command to contain %q, got:\n%s", want, cmd)
		}
	}
}

func TestDeploySSHKeyToServersSeparateExecTimeoutClosesConn(t *testing.T) {
	useTempKnownHosts(t)

	hostPEM, _, err := sshkey.GenerateKeyPair("ed25519", "kd-host", "")
	if err != nil {
		t.Fatal(err)
	}
	hostSigner, err := ssh.ParsePrivateKey([]byte(hostPEM))
	if err != nil {
		t.Fatal(err)
	}
	scfg := &ssh.ServerConfig{
		PasswordCallback: func(c ssh.ConnMetadata, pass []byte) (*ssh.Permissions, error) {
			if c.User() == "root" && string(pass) == "pw" {
				return nil, nil
			}
			return nil, ssh.ErrNoAuth
		},
	}
	scfg.AddHostKey(hostSigner)

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	var connClosed atomic.Bool
	connClosedCh := make(chan struct{}, 1)
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(nc net.Conn) {
				defer func() {
					_ = nc.Close()
					connClosed.Store(true)
					select {
					case connClosedCh <- struct{}{}:
					default:
					}
				}()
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
								_ = r.Reply(true, nil)
							}
						}
					}(ch, cr)
				}
			}(c)
		}
	}()

	store, err := vault.Open(filepath.Join(t.TempDir(), "vault.gsv"), testNoopProtector{})
	if err != nil {
		t.Fatalf("vault.Open: %v", err)
	}
	defer store.Close()

	keyMeta, err := store.GenerateSSHKey("deploy-key", "ed25519", "", "unit-test")
	if err != nil {
		t.Fatalf("GenerateSSHKey: %v", err)
	}
	addr := ln.Addr().(*net.TCPAddr)
	srvView, err := store.SaveServer(models.ServerSaveRequest{
		Name:           "StallDeploySrv",
		Host:           addr.IP.String(),
		Port:           addr.Port,
		Username:       "root",
		AuthType:       models.AuthPassword,
		Password:       "pw",
		TimeoutSeconds: 5,
	})
	if err != nil {
		t.Fatalf("SaveServer: %v", err)
	}

	prevExecTimeout := keyDeployExecTimeout
	keyDeployExecTimeout = 200 * time.Millisecond
	t.Cleanup(func() { keyDeployExecTimeout = prevExecTimeout })

	m := NewManager(store, nil)
	start := time.Now()
	results, err := m.DeploySSHKeyToServers(context.Background(), keyMeta.ID, []string{srvView.ID}, 0)
	elapsed := time.Since(start)
	if err != nil {
		t.Fatalf("DeploySSHKeyToServers returned top-level error: %v", err)
	}
	if len(results) != 1 || results[0].OK {
		t.Fatalf("expected 1 failed deploy result on exec timeout, got %+v", results)
	}
	if elapsed > 2*time.Second {
		t.Fatalf("DeploySSHKeyToServers hung for %v past exec timeout", elapsed)
	}

	select {
	case <-connClosedCh:
	case <-time.After(2 * time.Second):
		t.Fatal("expected deployKeyToOneServer to close single-use SSH connection when execCtx timed out")
	}
	if !connClosed.Load() {
		t.Fatal("expected underlying TCP connection closed")
	}
}

type mockHardeningHost struct {
	t               *testing.T
	hostSigner      ssh.Signer
	mu              sync.Mutex
	installedPubKey ssh.PublicKey
	allowKeyAuth    bool
	allowPassAuth   bool
	hardenApplied   bool
	rollbackCalled  bool
	cleanupCalled   bool
	lastSudoStdin   string
	lnOld           net.Listener
	lnNew           net.Listener
	openNewPort     bool
}

func newMockHardeningHost(t *testing.T, allowKeyOnProbe1, openNewPortOnApply bool) *mockHardeningHost {
	t.Helper()
	hostPEM, _, err := sshkey.GenerateKeyPair("ed25519", "harden-host", "")
	if err != nil {
		t.Fatal(err)
	}
	signer, err := ssh.ParsePrivateKey([]byte(hostPEM))
	if err != nil {
		t.Fatal(err)
	}
	lnOld, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = lnOld.Close() })

	mh := &mockHardeningHost{
		t:             t,
		hostSigner:    signer,
		allowKeyAuth:  allowKeyOnProbe1,
		allowPassAuth: true,
		lnOld:         lnOld,
		openNewPort:   openNewPortOnApply,
	}
	go mh.acceptLoop(lnOld)
	return mh
}

func (mh *mockHardeningHost) serverCfg() *ssh.ServerConfig {
	scfg := &ssh.ServerConfig{
		PasswordCallback: func(c ssh.ConnMetadata, pass []byte) (*ssh.Permissions, error) {
			mh.mu.Lock()
			ok := mh.allowPassAuth && c.User() == "ubuntu" && string(pass) == "sudo-pw-777"
			mh.mu.Unlock()
			if ok {
				return nil, nil
			}
			return nil, ssh.ErrNoAuth
		},
		PublicKeyCallback: func(c ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
			mh.mu.Lock()
			ok := mh.allowKeyAuth && mh.installedPubKey != nil && c.User() == "ubuntu" && bytes.Equal(key.Marshal(), mh.installedPubKey.Marshal())
			mh.mu.Unlock()
			if ok {
				return nil, nil
			}
			return nil, ssh.ErrNoAuth
		},
	}
	scfg.AddHostKey(mh.hostSigner)
	return scfg
}

func (mh *mockHardeningHost) acceptLoop(ln net.Listener) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go mh.serveConn(c)
	}
}

func (mh *mockHardeningHost) serveConn(nc net.Conn) {
	defer nc.Close()
	sc, chs, reqs, err := ssh.NewServerConn(nc, mh.serverCfg())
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
				if r.Type != "exec" {
					if r.WantReply {
						_ = r.Reply(false, nil)
					}
					continue
				}
				cmd := ""
				if len(r.Payload) >= 4 {
					n := binary.BigEndian.Uint32(r.Payload[:4])
					if int(4+n) <= len(r.Payload) {
						cmd = string(r.Payload[4 : 4+n])
					}
				}
				_ = r.Reply(true, nil)
				code := mh.handleExec(cmd, ch)
				_, _ = ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{code}))
				return
			}
		}(ch, cr)
	}
}

func (mh *mockHardeningHost) handleExec(cmd string, ch ssh.Channel) uint32 {
	if cmd == "true" {
		return 0
	}
	if strings.Contains(cmd, "authorized_keys") {
		idx := strings.LastIndex(cmd, "'ssh-")
		if idx >= 0 {
			rawKey := strings.Trim(cmd[idx:], "'")
			if pk, _, _, _, err := ssh.ParseAuthorizedKey([]byte(rawKey)); err == nil {
				mh.mu.Lock()
				mh.installedPubKey = pk
				mh.mu.Unlock()
			}
		}
		return 0
	}
	stdinBytes, _ := io.ReadAll(ch)
	mh.mu.Lock()
	defer mh.mu.Unlock()
	if len(stdinBytes) > 0 {
		mh.lastSudoStdin = string(stdinBytes)
	}
	switch {
	case strings.Contains(cmd, "BEGIN GravitySSH Hardening"):
		mh.hardenApplied = true
		mh.allowPassAuth = false
		if mh.openNewPort && mh.lnNew != nil {
			go mh.acceptLoop(mh.lnNew)
		}
		return 0
	case strings.Contains(cmd, "HAD_GSSH_DROPIN=0; SOCK_UNIT="):
		mh.rollbackCalled = true
		mh.allowPassAuth = true
		return 0
	case strings.Contains(cmd, "rm -rf -- \"/etc/ssh/.gravityssh-bak."):
		mh.cleanupCalled = true
		return 0
	default:
		return 0
	}
}

func TestDeploySSHKeyPreProbeAbortHardeningPortSwitchAndStepERollback(t *testing.T) {
	khPath := useTempKnownHosts(t)

	prevPostProbe := keyDeployPostProbeDialTimeout
	keyDeployPostProbeDialTimeout = 300 * time.Millisecond
	t.Cleanup(func() { keyDeployPostProbeDialTimeout = prevPostProbe })

	store, err := vault.Open(filepath.Join(t.TempDir(), "vault.gsv"), testNoopProtector{})
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()

	keyMeta, err := store.GenerateSSHKey("prod-ed25519", "ed25519", "", "ops")
	if err != nil {
		t.Fatal(err)
	}
	m := NewManager(store, nil)
	m.SetKnownHostsPath(khPath)

	// Invalid port validation.
	if _, err := m.DeploySSHKeyToServers(context.Background(), keyMeta.ID, []string{"x"}, 70000); err == nil {
		t.Fatal("expected invalid port 70000 to be rejected")
	}

	// 1. Pre-probe failure (Step B): must abort BEFORE Step D without touching sshd_config or wiping Vault password.
	mh1 := newMockHardeningHost(t, false, false)
	addr1 := mh1.lnOld.Addr().(*net.TCPAddr)
	srv1, err := store.SaveServer(models.ServerSaveRequest{
		Name: "PreProbeFail", Host: addr1.IP.String(), Port: addr1.Port,
		Username: "ubuntu", AuthType: models.AuthPassword, Password: "sudo-pw-777", TimeoutSeconds: 3,
	})
	if err != nil {
		t.Fatal(err)
	}
	res1, err := m.DeploySSHKeyToServers(context.Background(), keyMeta.ID, []string{srv1.ID}, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(res1) != 1 || res1[0].OK || res1[0].Message != "密钥验证失败，未修改服务配置" {
		t.Fatalf("unexpected Step B abort result: %+v", res1)
	}
	mh1.mu.Lock()
	applied1 := mh1.hardenApplied
	mh1.mu.Unlock()
	if applied1 {
		t.Fatal("CRITICAL: Step D ran despite Step B key-auth probe failure!")
	}
	gotSrv1, _ := store.GetServerInternal(srv1.ID)
	if gotSrv1.Password != "sudo-pw-777" || gotSrv1.AuthType != models.AuthPassword {
		t.Fatalf("expected Vault server untouched on Step B abort, got %+v", gotSrv1)
	}

	// 2. Full Hardening + Port Migration (Steps A->F): stdin sudo password, known_hosts migration, Vault password wipe!
	mh2 := newMockHardeningHost(t, true, true)
	lnNew2, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer lnNew2.Close()
	mh2.lnNew = lnNew2
	oldAddr2 := mh2.lnOld.Addr().(*net.TCPAddr)
	newPort2 := lnNew2.Addr().(*net.TCPAddr).Port

	srv2, err := store.SaveServer(models.ServerSaveRequest{
		Name: "HardenedPortSwitch", Host: oldAddr2.IP.String(), Port: oldAddr2.Port,
		Username: "ubuntu", AuthType: models.AuthPassword, Password: "sudo-pw-777", TimeoutSeconds: 3,
	})
	if err != nil {
		t.Fatal(err)
	}
	res2, err := m.DeploySSHKeyToServers(context.Background(), keyMeta.ID, []string{srv2.ID, " " + srv2.ID + " "}, newPort2)
	if err != nil {
		t.Fatal(err)
	}
	wantMsg2 := fmt.Sprintf("已部署 · 端口 %d", newPort2)
	if len(res2) != 1 || !res2[0].OK || res2[0].Message != wantMsg2 {
		t.Fatalf("unexpected port-switch deploy result: %+v (want %q)", res2, wantMsg2)
	}
	mh2.mu.Lock()
	if !mh2.hardenApplied || !mh2.cleanupCalled || mh2.rollbackCalled || mh2.lastSudoStdin != "sudo-pw-777\n" {
		t.Fatalf("unexpected hardening host state: applied=%v cleanup=%v rb=%v stdin=%q", mh2.hardenApplied, mh2.cleanupCalled, mh2.rollbackCalled, mh2.lastSudoStdin)
	}
	mh2.mu.Unlock()

	gotSrv2, err := store.GetServerInternal(srv2.ID)
	if err != nil {
		t.Fatal(err)
	}
	if gotSrv2.AuthType != models.AuthKey || gotSrv2.SSHKeyID != keyMeta.ID || gotSrv2.Password != "" || gotSrv2.Port != newPort2 {
		t.Fatalf("expected hardened server AuthKey, empty Password, Port=%d; got %+v", newPort2, gotSrv2)
	}
	khRaw, err := os.ReadFile(khPath)
	if err != nil {
		t.Fatal(err)
	}
	wantHostToken := fmt.Sprintf("[%s]:%d", oldAddr2.IP.String(), newPort2)
	if !strings.Contains(string(khRaw), wantHostToken) {
		t.Fatalf("expected known_hosts to contain migrated %s, got:\n%s", wantHostToken, string(khRaw))
	}

	// 3. Post-probe failure (Step E): new port closed/blocked -> automatic rollback over conn1 & Vault unchanged!
	mh3 := newMockHardeningHost(t, true, false)
	closedLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	blockedPort := closedLn.Addr().(*net.TCPAddr).Port
	_ = closedLn.Close()

	oldAddr3 := mh3.lnOld.Addr().(*net.TCPAddr)
	srv3, err := store.SaveServer(models.ServerSaveRequest{
		Name: "RollbackSrv", Host: oldAddr3.IP.String(), Port: oldAddr3.Port,
		Username: "ubuntu", AuthType: models.AuthPassword, Password: "sudo-pw-777", TimeoutSeconds: 3,
	})
	if err != nil {
		t.Fatal(err)
	}
	res3, err := m.DeploySSHKeyToServers(context.Background(), keyMeta.ID, []string{srv3.ID}, blockedPort)
	if err != nil {
		t.Fatal(err)
	}
	if len(res3) != 1 || res3[0].OK || !strings.Contains(res3[0].Message, fmt.Sprintf("端口 %d 未连通，已回滚", blockedPort)) {
		t.Fatalf("expected Step E rollback message, got %+v", res3)
	}
	mh3.mu.Lock()
	rb3 := mh3.rollbackCalled
	mh3.mu.Unlock()
	if !rb3 {
		t.Fatal("CRITICAL: expected Step E failure to execute remote rollback script over conn1!")
	}
	gotSrv3, _ := store.GetServerInternal(srv3.ID)
	if gotSrv3.Port != oldAddr3.Port || gotSrv3.Password != "sudo-pw-777" || gotSrv3.AuthType != models.AuthPassword {
		t.Fatalf("expected Vault server unchanged after Step E rollback, got %+v", gotSrv3)
	}
}
