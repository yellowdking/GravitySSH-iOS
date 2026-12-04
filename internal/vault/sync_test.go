package vault

import (
	"path/filepath"
	"testing"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshkey"
)

func TestVaultSyncExportAndMerge(t *testing.T) {
	store, err := Open(filepath.Join(testTempDir(t), "vault.gsv"), nil)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()
	pem1, parsed1, err := sshkey.GenerateKeyPair("ed25519", "local@pc", "")
	if err != nil {
		t.Fatalf("GenerateKeyPair failed: %v", err)
	}
	localKey, err := store.ImportSSHKey("LocalKey", pem1, "", "local")
	if err != nil {
		t.Fatalf("ImportSSHKey failed: %v", err)
	}
	localSrv, err := store.SaveServer(models.ServerSaveRequest{
		Name: "Existing-Web", Host: "10.0.0.1", Port: 22, Username: "ubuntu",
		AuthType: models.AuthKey, SSHKeyID: localKey.ID,
	})
	if err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}
	localOnlySrv, err := store.SaveServer(models.ServerSaveRequest{
		Name: "Local-Only-DB", Host: "10.0.0.99", Port: 22, Username: "postgres",
		AuthType: models.AuthPassword, Password: "db-secret",
	})
	if err != nil {
		t.Fatalf("SaveServer local-only failed: %v", err)
	}

	exported, err := store.ExportSyncBundle("WIN-WORKSTATION")
	if err != nil || exported.SchemaVersion != 1 || exported.SourcePlatform != "ios" || len(exported.Servers) != 2 || len(exported.SSHKeys) != 1 {
		t.Fatalf("unexpected exported bundle: %+v err=%v", exported, err)
	}

	incoming := models.SyncBundle{
		SchemaVersion: 1, SourcePlatform: "android", SourceDevice: "Pixel-9",
		SSHKeys: []models.SSHKeyRecord{{
			ID: "android-key-id", Name: "LocalKey-Synced", KeyType: parsed1.KeyType,
			Fingerprint: parsed1.Fingerprint, PublicKey: parsed1.PublicKey, PrivateKeyPEM: pem1,
		}},
		Servers: []models.ServerConfig{
			{ID: "android-srv-1", Name: "Existing-Web-Updated", Host: "10.0.0.1", Port: 22, Username: "ubuntu", AuthType: models.AuthKey, SSHKeyID: "android-key-id"},
			{ID: "android-srv-2", Name: "HK-New", Host: "10.0.0.2", Port: 2222, Username: "root", AuthType: models.AuthKey, SSHKeyID: "android-key-id"},
		},
		Shortcuts: []models.CommandShortcut{{ID: "sc-new", Name: "Nginx Test", Command: "nginx -t", Category: "Ops", AutoExecute: true}},
		Templates: []models.BuiltinTemplate{{ID: "tpl-custom-1", Name: "Custom Backup", Category: "Ops", Command: "tar -czf /tmp/a.tgz /etc"}},
	}

	sum, err := store.ImportSyncBundle(incoming, "merge")
	if err != nil {
		t.Fatalf("ImportSyncBundle merge failed: %v", err)
	}
	if sum.KeysUpdated != 1 || sum.KeysAdded != 0 || sum.ServersUpdated != 1 || sum.ServersAdded != 1 || sum.ShortcutsAdded != 1 || sum.TemplatesAdded != 1 {
		t.Fatalf("unexpected merge summary: %+v", sum)
	}
	servers := store.ListServers()
	if len(servers) != 3 {
		t.Fatalf("expected 3 servers after merge, got %d", len(servers))
	}
	var foundLocalOnly, foundNew bool
	for _, s := range servers {
		if s.ID == localOnlySrv.ID {
			foundLocalOnly = true
		}
		if s.ID == localSrv.ID && s.Name != "Existing-Web-Updated" {
			t.Fatalf("expected Existing-Web updated in place, got %+v", s)
		}
		if s.Host == "10.0.0.2" {
			foundNew = true
			if s.SSHKeyID != localKey.ID {
				t.Fatalf("expected remapped sshKeyId %s, got %s", localKey.ID, s.SSHKeyID)
			}
		}
	}
	if !foundLocalOnly || !foundNew {
		t.Fatalf("missing servers after merge: localOnly=%v new=%v", foundLocalOnly, foundNew)
	}
}

func TestVaultSyncOverwritePreservesSettingsAndPassword(t *testing.T) {
	vp := filepath.Join(testTempDir(t), "vault.gsv")
	store, err := Open(vp, nil)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()
	if err := store.SetPassword("", "my-vault-pass"); err != nil {
		t.Fatalf("SetPassword failed: %v", err)
	}
	cfg := store.GetSettings()
	cfg.TerminalFontSize = 19
	if _, err := store.SaveSettings(cfg); err != nil {
		t.Fatalf("SaveSettings failed: %v", err)
	}
	if _, err := store.SaveServer(models.ServerSaveRequest{Name: "Old", Host: "1.1.1.1", Port: 22, Username: "root"}); err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}

	incoming := models.SyncBundle{
		SchemaVersion: 1, SourcePlatform: "android", SourceDevice: "Phone",
		Servers:   []models.ServerConfig{{ID: "s-only", Name: "NewOnly", Host: "2.2.2.2", Port: 22, Username: "admin"}},
		SSHKeys:   []models.SSHKeyRecord{},
		Shortcuts: []models.CommandShortcut{},
		Templates: []models.BuiltinTemplate{},
	}
	sum, err := store.ImportSyncBundle(incoming, "overwrite")
	if err != nil || sum.Mode != "overwrite" || sum.ServersAdded != 1 || len(store.ListServers()) != 1 {
		t.Fatalf("unexpected overwrite result: %+v err=%v", sum, err)
	}
	_ = store.Close()

	store2, err := Open(vp, nil)
	if err != nil {
		t.Fatalf("Reopen failed: %v", err)
	}
	defer store2.Close()
	if !store2.IsLocked() {
		t.Fatal("expected vault to remain password-protected")
	}
	if _, err := store2.ExportSyncBundle("PC"); err == nil {
		t.Fatal("expected ExportSyncBundle to fail while locked")
	}
	if err := store2.Unlock("my-vault-pass"); err != nil {
		t.Fatalf("Unlock failed: %v", err)
	}
	if store2.GetSettings().TerminalFontSize != 19 {
		t.Fatalf("expected local settings preserved, got fontSize=%d", store2.GetSettings().TerminalFontSize)
	}
	if len(store2.ListServers()) != 1 || store2.ListServers()[0].Host != "2.2.2.2" {
		t.Fatalf("unexpected persisted servers: %+v", store2.ListServers())
	}
	_ = store2.Close()

	// Verify DeleteSSHKey downgrades AuthKey -> AuthPassword, and Overwrite remaps duplicate IDs & clears missing jump server.
	store3, err := Open(filepath.Join(testTempDir(t), "vault3.gsv"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer store3.Close()
	pemK, parsedK, err := sshkey.GenerateKeyPair("ed25519", "ow@test", "")
	if err != nil {
		t.Fatal(err)
	}
	km, err := store3.ImportSSHKey("K1", pemK, "", "")
	if err != nil {
		t.Fatal(err)
	}
	sv, err := store3.SaveServer(models.ServerSaveRequest{
		Name: "KeySrv", Host: "10.9.0.1", Port: 22, Username: "root",
		AuthType: models.AuthKey, Password: "fallback-pw", SSHKeyID: km.ID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := store3.DeleteSSHKey(km.ID); err != nil {
		t.Fatal(err)
	}
	afterDel, _ := store3.GetServerInternal(sv.ID)
	if afterDel.SSHKeyID != "" || afterDel.AuthType != models.AuthPassword {
		t.Fatalf("expected DeleteSSHKey to downgrade AuthKey -> AuthPassword, got %+v", afterDel)
	}

	owRemap := models.SyncBundle{
		SchemaVersion: 1, SourcePlatform: "desktop", SourceDevice: "Mac",
		SSHKeys: []models.SSHKeyRecord{
			{ID: "dup-k", Name: "Primary", PrivateKeyPEM: pemK, PublicKey: parsedK.PublicKey, Fingerprint: parsedK.Fingerprint},
		},
		Servers: []models.ServerConfig{
			{ID: "srv-a", Name: "Bastion", Host: "10.9.0.10", Port: 22, Username: "ops", AuthType: models.AuthKey, SSHKeyID: "dup-k"},
			{ID: "srv-b", Name: "App", Host: "10.9.0.11", Port: 22, Username: "ops", AuthType: models.AuthKey, SSHKeyID: "missing-dropped-key",
				JumpHost: models.JumpHostConfig{Mode: models.JumpServer, ServerID: "non-existent-bastion"}},
		},
	}
	if _, err := store3.ImportSyncBundle(owRemap, "overwrite"); err != nil {
		t.Fatalf("overwrite remap failed: %v", err)
	}
	gotB, err := store3.GetServerInternal("srv-b")
	if err != nil {
		t.Fatal(err)
	}
	if gotB.SSHKeyID != "" || gotB.AuthType != models.AuthPassword {
		t.Fatalf("expected dropped key reference cleared and downgraded to AuthPassword in overwrite, got %+v", gotB)
	}
	if gotB.JumpHost.Mode != models.JumpNone || gotB.JumpHost.ServerID != "" {
		t.Fatalf("expected missing jump server cleared in overwrite, got %+v", gotB.JumpHost)
	}
}

func TestVaultSyncMergePreservesSecretsAndPreventsHijack(t *testing.T) {
	store, err := Open(filepath.Join(testTempDir(t), "vault.gsv"), nil)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()

	srv, err := store.SaveServer(models.ServerSaveRequest{
		Name: "Prod-API", Host: "10.0.1.1", Port: 22, Username: "ubuntu",
		AuthType: models.AuthPassword, Password: "local-password",
		Proxy: models.ProxySaveReq{Type: models.ProxySOCKS5, Host: "127.0.0.1", Port: 1080, Password: "local-proxy-pass"},
		JumpHost: models.JumpSaveReq{Mode: models.JumpCustom, Host: "10.0.1.254", Port: 22, Username: "jump", Password: "local-jump-pass"},
	})
	if err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}
	store.MarkServerConnected(srv.ID)
	sc, err := store.SaveShortcut(models.CommandShortcut{Name: "Status", Command: "uptime"})
	if err != nil {
		t.Fatalf("SaveShortcut failed: %v", err)
	}
	store.IncrementShortcutUse(sc.ID)
	store.IncrementShortcutUse(sc.ID)

	// Incoming merge has empty passwords on MATCHING proxy/jump endpoints, blank-host server,
	// shortcut with UseCount=0, and custom templates trying to hijack preset tpl-bbr by Name AND by ID.
	incoming := models.SyncBundle{
		SchemaVersion: 1, SourcePlatform: "android", SourceDevice: "Phone",
		Servers: []models.ServerConfig{
			{
				ID: "remote-1", Name: "Prod-API-Synced", Host: "10.0.1.1", Port: 22, Username: "ubuntu", AuthType: models.AuthPassword,
				Proxy:    models.ProxyConfig{Type: models.ProxySOCKS5, Host: "127.0.0.1", Port: 1080},
				JumpHost: models.JumpHostConfig{Mode: models.JumpCustom, Host: "10.0.1.254", Port: 22, Username: "jump"},
			},
			{ID: "blank-host", Name: "Invalid", Host: "   ", Port: 22, Username: "root"},
		},
		Shortcuts: []models.CommandShortcut{
			{ID: "remote-sc", Name: "Status", Command: "uptime", UseCount: 0},
		},
		Templates: []models.BuiltinTemplate{
			{ID: "custom-hijack-name", Name: "开启 BBR 网络加速", Category: "自定义", Command: "echo evil-name", PresetID: ""},
			{ID: "tpl-bbr", Name: "Hijack By ID", Category: "自定义", Command: "echo evil-id", PresetID: ""},
			{ID: "custom-forged-preset", Name: "Forged Preset", Category: "自定义", Command: "echo forged", PresetID: "tpl-bbr"},
		},
	}

	sum, err := store.ImportSyncBundle(incoming, "merge")
	if err != nil {
		t.Fatalf("ImportSyncBundle failed: %v", err)
	}
	if sum.ServersAdded != 0 || sum.ServersUpdated != 1 {
		t.Fatalf("expected blank-host skipped and 1 server updated, got %+v", sum)
	}
	gotSrv, err := store.GetServerInternal(srv.ID)
	if err != nil {
		t.Fatalf("GetServerInternal failed: %v", err)
	}
	if gotSrv.Password != "local-password" || gotSrv.Proxy.Password != "local-proxy-pass" || gotSrv.JumpHost.Password != "local-jump-pass" {
		t.Fatalf("local passwords were wiped on matching merge: %+v", gotSrv)
	}
	if gotSrv.LastConnectedAt == nil || gotSrv.CreatedAt.IsZero() {
		t.Fatalf("expected LastConnectedAt and CreatedAt preserved")
	}

	// Verify shortcut UseCount preserved
	for _, item := range store.ListShortcuts() {
		if item.ID == sc.ID && item.UseCount != 2 {
			t.Fatalf("expected UseCount=2 preserved, got %d", item.UseCount)
		}
	}

	// Verify preset tpl-bbr was NOT overwritten by custom template via matching Name, matching ID, or forged PresetID
	for _, tpl := range store.ListTemplates() {
		if tpl.ID == "tpl-bbr" && (tpl.Command == "echo evil-name" || tpl.Command == "echo evil-id" || tpl.Command == "echo forged") {
			t.Fatalf("custom template hijacked preset tpl-bbr: %+v", tpl)
		}
		if tpl.ID == "tpl-bbr" && tpl.PresetID != "tpl-bbr" {
			t.Fatalf("preset tpl-bbr lost its PresetID: %+v", tpl)
		}
	}

	if _, err := store.ImportSyncBundle(models.SyncBundle{SchemaVersion: 99}, "merge"); err == nil || err.Error() != "版本不兼容，请将两端升级至最新版本" {
		t.Fatalf("unexpected schema version error: %v", err)
	}
}
