package vault

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshkey"
)

func testTempDir(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	t.Cleanup(func() {
		for i := 0; i < 25; i++ {
			if err := os.RemoveAll(dir); err == nil {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
	})
	return dir
}

func TestVaultEncryptedPersistenceAndSecretIsolation(t *testing.T) {
	tmpDir := testTempDir(t)
	vaultPath := filepath.Join(tmpDir, "vault.gsv")

	store, err := Open(vaultPath, nil)
	if err != nil {
		t.Fatalf("Open vault failed: %v", err)
	}
	defer store.Close()

	// Import an SSH key
	privPEM, _, err := sshkey.GenerateKeyPair("ed25519", "prod@srv", "key-secret-pass")
	if err != nil {
		t.Fatalf("GenerateKeyPair failed: %v", err)
	}
	meta, err := store.ImportSSHKey("Prod Key", privPEM, "key-secret-pass", "production")
	if err != nil {
		t.Fatalf("ImportSSHKey failed: %v", err)
	}
	if !meta.HasPassphrase {
		t.Fatal("expected HasPassphrase=true")
	}

	// Save a server with password, proxy password, and jump host
	srv, err := store.SaveServer(models.ServerSaveRequest{
		Name:     "HK-Node",
		Group:    "Prod",
		Host:     "10.0.0.10",
		Port:     2222,
		Username: "ubuntu",
		AuthType: models.AuthBoth,
		Password: "super-secret-password-999",
		SSHKeyID: meta.ID,
		Proxy: models.ProxySaveReq{
			Type:     models.ProxySOCKS5,
			Host:     "127.0.0.1",
			Port:     1080,
			Username: "proxyuser",
			Password: "proxy-secret-password",
		},
	})
	if err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}
	if !srv.HasPassword || !srv.Proxy.HasPassword {
		t.Fatal("expected HasPassword flags to be true")
	}

	// Save a shortcut
	sc, err := store.SaveShortcut(models.CommandShortcut{
		Name:        "重启Nginx",
		Command:     "sudo nginx -t && sudo systemctl reload nginx",
		Category:    "运维",
		AutoExecute: true,
	})
	if err != nil {
		t.Fatalf("SaveShortcut failed: %v", err)
	}

	// Record a command and close store to flush debounced history writes
	if _, err := store.RecordCommand(srv.ID, srv.Name, "sess-1", "docker compose up -d"); err != nil {
		t.Fatalf("RecordCommand failed: %v", err)
	}
	if err := store.Close(); err != nil {
		t.Fatalf("Close vault failed: %v", err)
	}

	// Verify raw file on disk contains NO plaintext secrets (keys, passwords, shortcuts)
	diskBytes, err := os.ReadFile(vaultPath)
	if err != nil {
		t.Fatalf("read vault file failed: %v", err)
	}
	for _, needle := range []string{
		"BEGIN OPENSSH PRIVATE KEY",
		"super-secret-password-999",
		"proxy-secret-password",
		"key-secret-pass",
		"sudo nginx -t",
		"docker compose up -d",
	} {
		if bytes.Contains(diskBytes, []byte(needle)) {
			t.Fatalf("plaintext secret %q leaked into encrypted vault file on disk!", needle)
		}
	}

	// Re-open vault from disk and verify everything loads back cleanly
	store2, err := Open(vaultPath, nil)
	if err != nil {
		t.Fatalf("Re-open vault failed: %v", err)
	}
	defer store2.Close()

	keys := store2.ListSSHKeys()
	if len(keys) != 1 || keys[0].ID != meta.ID || keys[0].UsageCount != 1 {
		t.Fatalf("unexpected keys after reload: %+v", keys)
	}
	internalKey, err := store2.GetSSHKeyInternal(meta.ID)
	if err != nil || internalKey.Passphrase != "key-secret-pass" {
		t.Fatalf("internal key reload mismatch: %v", err)
	}

	// Update server keeping existing password
	updated, err := store2.SaveServer(models.ServerSaveRequest{
		ID:                   srv.ID,
		Name:                 "HK-Node-Renamed",
		Host:                 "10.0.0.10",
		Port:                 2222,
		Username:             "ubuntu",
		AuthType:             models.AuthBoth,
		KeepExistingPassword: true,
		SSHKeyID:             meta.ID,
		Proxy: models.ProxySaveReq{
			Type:                 models.ProxySOCKS5,
			Host:                 "127.0.0.1",
			Port:                 1080,
			Username:             "proxyuser",
			KeepExistingPassword: true,
		},
	})
	if err != nil {
		t.Fatalf("update server failed: %v", err)
	}
	if !updated.HasPassword || !updated.Proxy.HasPassword {
		t.Fatal("KeepExistingPassword failed to preserve secrets")
	}
	internalSrv, err := store2.GetServerInternal(srv.ID)
	if err != nil || internalSrv.Password != "super-secret-password-999" || internalSrv.Proxy.Password != "proxy-secret-password" {
		t.Fatalf("preserved passwords mismatch")
	}

	// Verify shortcut and history persisted
	foundSc := false
	for _, item := range store2.ListShortcuts() {
		if item.ID == sc.ID && item.Command == "sudo nginx -t && sudo systemctl reload nginx" {
			foundSc = true
		}
	}
	if !foundSc {
		t.Fatal("shortcut not found after reload")
	}
	hist := store2.ListHistory(srv.ID, 10)
	if len(hist) != 1 || hist[0].Command != "docker compose up -d" {
		t.Fatalf("unexpected history: %+v", hist)
	}
	_ = store2.Close()
}

type failingProtector struct {
	failProtect bool
}

func (f *failingProtector) Protect(p []byte) ([]byte, error) {
	if f.failProtect {
		return nil, os.ErrPermission
	}
	return append([]byte(nil), p...), nil
}
func (f *failingProtector) Unprotect(c []byte) ([]byte, error) { return append([]byte(nil), c...), nil }
func (f *failingProtector) EngineName() string                 { return "test-mock" }
func (f *failingProtector) IsMachineBound() bool               { return false }
func (f *failingProtector) IsUserBound() bool                  { return false }

func TestVaultMutationRollbackOnSaveFailure(t *testing.T) {
	fp := &failingProtector{}
	vaultPath := filepath.Join(testTempDir(t), "vault.gsv")
	store, err := Open(vaultPath, fp)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()

	srv, err := store.SaveServer(models.ServerSaveRequest{Name: "S1", Host: "10.0.0.1", Username: "root"})
	if err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}

	// Force saveLocked() to fail and verify RAM is rolled back cleanly
	fp.failProtect = true
	if _, err := store.SaveServer(models.ServerSaveRequest{Name: "S2", Host: "10.0.0.2", Username: "root"}); err == nil {
		t.Fatal("expected SaveServer to fail when protector fails")
	}
	if len(store.ListServers()) != 1 {
		t.Fatalf("expected rollback to 1 server, got %d", len(store.ListServers()))
	}
	if err := store.DeleteServer(srv.ID); err == nil {
		t.Fatal("expected DeleteServer to fail")
	}
	if len(store.ListServers()) != 1 {
		t.Fatalf("expected DeleteServer rollback to keep server, got %d", len(store.ListServers()))
	}

	// Verify UTF-8 rune slicing in SaveShortcut auto-name
	fp.failProtect = false
	chineseCmd := "echo 一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十"
	sc, err := store.SaveShortcut(models.CommandShortcut{Command: chineseCmd})
	if err != nil {
		t.Fatalf("SaveShortcut failed: %v", err)
	}
	if !bytes.Equal([]byte(sc.Name), []byte(string([]rune(chineseCmd)[:32])+"...")) {
		t.Fatalf("expected clean UTF-8 rune truncation, got %q", sc.Name)
	}
}

type countingProtector struct {
	protectCalls int
}

func (c *countingProtector) Protect(p []byte) ([]byte, error) {
	c.protectCalls++
	return append([]byte(nil), p...), nil
}
func (c *countingProtector) Unprotect(b []byte) ([]byte, error) {
	return append([]byte(nil), b...), nil
}
func (c *countingProtector) EngineName() string   { return "counting-mock" }
func (c *countingProtector) IsMachineBound() bool { return false }
func (c *countingProtector) IsUserBound() bool    { return false }

func TestRecordCommandCoalescingAndCachedPasswordSave(t *testing.T) {
	cp := &countingProtector{}
	vaultPath := filepath.Join(testTempDir(t), "vault.gsv")
	store, err := Open(vaultPath, cp)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()
	if err := store.SetPassword("", "fast-pw-123"); err != nil {
		t.Fatalf("SetPassword failed: %v", err)
	}

	callsBefore := cp.protectCalls
	for i := 0; i < 10; i++ {
		if _, err := store.RecordCommand("srv-1", "Node-1", "sess-1", "ls -la"); err != nil {
			t.Fatalf("RecordCommand #%d failed: %v", i, err)
		}
	}
	if cp.protectCalls != callsBefore {
		t.Fatalf("expected RecordCommand writes to coalesce instead of writing immediately: before=%d after=%d", callsBefore, cp.protectCalls)
	}
	if err := store.Close(); err != nil {
		t.Fatalf("Close failed: %v", err)
	}
	if cp.protectCalls != callsBefore+1 {
		t.Fatalf("expected exactly 1 coalesced flush on Close, got %d extra writes", cp.protectCalls-callsBefore)
	}

	reopened, err := Open(vaultPath, cp)
	if err != nil {
		t.Fatalf("Reopen failed: %v", err)
	}
	defer reopened.Close()
	if err := reopened.Unlock("fast-pw-123"); err != nil {
		t.Fatalf("Unlock failed after cached-key save: %v", err)
	}
	if hist := reopened.ListHistory("srv-1", 20); len(hist) != 10 {
		t.Fatalf("expected 10 persisted history entries, got %d", len(hist))
	}
}

func TestMarkServerConnectedAndShortcutUseCoalesceAndBindKey(t *testing.T) {
	cp := &countingProtector{}
	vaultPath := filepath.Join(testTempDir(t), "vault.gsv")
	store, err := Open(vaultPath, cp)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()
	srv, err := store.SaveServer(models.ServerSaveRequest{Name: "S1", Host: "10.0.0.1", Username: "root", Password: "pw"})
	if err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}
	sc, err := store.SaveShortcut(models.CommandShortcut{Name: "Uptime", Command: "uptime"})
	if err != nil {
		t.Fatalf("SaveShortcut failed: %v", err)
	}

	callsBefore := cp.protectCalls
	store.MarkServerConnected(srv.ID)
	store.IncrementShortcutUse(sc.ID)
	store.IncrementShortcutUse(sc.ID)
	if cp.protectCalls != callsBefore {
		t.Fatalf("expected MarkServerConnected and IncrementShortcutUse to coalesce instead of immediate disk encryption: before=%d after=%d", callsBefore, cp.protectCalls)
	}

	if err := store.BindSSHKeyToServer(srv.ID, "key-123"); err != nil {
		t.Fatalf("BindSSHKeyToServer failed: %v", err)
	}
	boundSrv, err := store.GetServerInternal(srv.ID)
	if err != nil {
		t.Fatalf("GetServerInternal failed: %v", err)
	}
	if boundSrv.SSHKeyID != "key-123" || boundSrv.AuthType != models.AuthBoth || boundSrv.LastConnectedAt == nil {
		t.Fatalf("unexpected bound server state: %+v", boundSrv)
	}
	if err := store.Close(); err != nil {
		t.Fatalf("Close failed: %v", err)
	}

	reopened, err := Open(vaultPath, cp)
	if err != nil {
		t.Fatalf("Reopen failed: %v", err)
	}
	defer reopened.Close()
	gotSrv, err := reopened.GetServerInternal(srv.ID)
	if err != nil || gotSrv.LastConnectedAt == nil || gotSrv.SSHKeyID != "key-123" {
		t.Fatalf("persisted server mismatch after coalesce+bind: %+v err=%v", gotSrv, err)
	}
	var gotUse int
	for _, item := range reopened.ListShortcuts() {
		if item.ID == sc.ID {
			gotUse = item.UseCount
		}
	}
	if gotUse != 2 {
		t.Fatalf("expected UseCount=2 persisted, got %d", gotUse)
	}
}

func TestSSHKeySequentialNamingRenameRollbackAndSyncMerge(t *testing.T) {
	fp := &failingProtector{}
	vaultPath := filepath.Join(testTempDir(t), "vault.gsv")
	store, err := Open(vaultPath, fp)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()

	// 1. Sequential default naming for GenerateSSHKey & ImportSSHKey (zero "GravitySSH-" prefix)
	k1, err := store.GenerateSSHKey("", "ed25519", "", "")
	if err != nil {
		t.Fatalf("GenerateSSHKey #1 failed: %v", err)
	}
	if k1.Name != "ed25519" || k1.Comment != "" {
		t.Fatalf("expected clean sequential name 'ed25519' and empty comment, got name=%q comment=%q", k1.Name, k1.Comment)
	}

	pem2, _, err := sshkey.GenerateKeyPair("ed25519", "", "")
	if err != nil {
		t.Fatal(err)
	}
	k2, err := store.ImportSSHKey("  \r\n\x00  ", pem2, "", "")
	if err != nil {
		t.Fatalf("ImportSSHKey #2 failed: %v", err)
	}
	if k2.Name != "ed25519-2" {
		t.Fatalf("expected sequential fallback 'ed25519-2' on blank import, got %q", k2.Name)
	}

	k3, err := store.GenerateSSHKey("", "ed25519", "", "")
	if err != nil || k3.Name != "ed25519-3" {
		t.Fatalf("expected 'ed25519-3', got %+v (err=%v)", k3, err)
	}

	r1, err := store.GenerateSSHKey("", "rsa2048", "", "")
	if err != nil || r1.Name != "rsa" {
		t.Fatalf("expected 'rsa', got %+v (err=%v)", r1, err)
	}
	r2, err := store.GenerateSSHKey("", "rsa2048", "", "")
	if err != nil || r2.Name != "rsa-2" {
		t.Fatalf("expected 'rsa-2', got %+v (err=%v)", r2, err)
	}

	// Bind k2 to a server so UsageCount is 1
	if _, err := store.SaveServer(models.ServerSaveRequest{
		Name: "VPS-2", Host: "10.0.0.2", Username: "root", AuthType: models.AuthKey, SSHKeyID: k2.ID,
	}); err != nil {
		t.Fatal(err)
	}

	// 2. RenameSSHKey validation (control chars, empty, 128-rune cap, missing ID)
	if _, err := store.RenameSSHKey(k2.ID, " \r\n\x00\t "); err == nil || !strings.Contains(err.Error(), "密钥名称不能为空") {
		t.Fatalf("expected empty/control-char rename rejection, got %v", err)
	}
	if _, err := store.RenameSSHKey("missing-id", "Valid"); err == nil {
		t.Fatal("expected missing key ID error")
	}

	longName := strings.Repeat("密", 150)
	renamedLong, err := store.RenameSSHKey(k2.ID, "  \x00"+longName+"\r\n ")
	if err != nil {
		t.Fatalf("RenameSSHKey 128-rune cap failed: %v", err)
	}
	if len([]rune(renamedLong.Name)) != 128 || renamedLong.UsageCount != 1 {
		t.Fatalf("expected 128 runes and UsageCount=1, got runes=%d usage=%d", len([]rune(renamedLong.Name)), renamedLong.UsageCount)
	}

	renamed, err := store.RenameSSHKey(k2.ID, "香港主力节点")
	if err != nil || renamed.Name != "香港主力节点" {
		t.Fatalf("RenameSSHKey failed: %+v err=%v", renamed, err)
	}

	// 3. Rollback on saveLocked() failure
	fp.failProtect = true
	if _, err := store.RenameSSHKey(k2.ID, "ShouldRollback"); err == nil {
		t.Fatal("expected RenameSSHKey error when saveLocked fails")
	}
	fp.failProtect = false
	recAfterRb, err := store.GetSSHKeyInternal(k2.ID)
	if err != nil || recAfterRb.Name != "香港主力节点" {
		t.Fatalf("expected RAM rollback to '香港主力节点', got %+v err=%v", recAfterRb, err)
	}

	// 4. Reject RenameSSHKey while vault is locked
	if err := store.LockBiometric(); err != nil {
		t.Fatal(err)
	}
	if _, err := store.RenameSSHKey(k2.ID, "WhileLocked"); err == nil {
		t.Fatal("expected RenameSSHKey error while vault locked")
	}
	if err := store.Unlock(""); err != nil {
		t.Fatal(err)
	}

	// 5. Sync merge updates Name and increments sum.KeysUpdated
	peerStore, err := Open(filepath.Join(testTempDir(t), "peer.gsv"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer peerStore.Close()
	if _, err := peerStore.ImportSSHKey("id_ed25519_vps2", pem2, "", ""); err != nil {
		t.Fatal(err)
	}
	bundle, err := store.ExportSyncBundle("Device-A")
	if err != nil {
		t.Fatal(err)
	}
	sum, err := peerStore.ImportSyncBundle(bundle, "merge")
	if err != nil {
		t.Fatalf("ImportSyncBundle merge failed: %v", err)
	}
	if sum.KeysUpdated != 1 {
		t.Fatalf("expected KeysUpdated=1 when key Name changed via sync, got %+v", sum)
	}
	foundUpdated := false
	for _, pk := range peerStore.ListSSHKeys() {
		if pk.Fingerprint == k2.Fingerprint && pk.Name == "香港主力节点" {
			foundUpdated = true
		}
	}
	if !foundUpdated {
		t.Fatalf("expected peer vault key name updated to '香港主力节点', got %+v", peerStore.ListSSHKeys())
	}
}
