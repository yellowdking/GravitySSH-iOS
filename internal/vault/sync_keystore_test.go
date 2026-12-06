package vault

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/crypto"
	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshkey"
	"github.com/yellowdking/synctool/sdk/go/envelope"
)

func TestVaultSchemaV6LegacyRelayMigrationAndSecretIsolation(t *testing.T) {
	enc := crypto.NewEnvelopeCrypto(nil)

	// 1. Legacy v5 vault with bare gssh-sync-v2 URL -> must clear SyncRelayURL and leave CustomRelay nil.
	barePath := filepath.Join(testTempDir(t), "legacy_bare.gsv")
	bareRaw := []byte(`{"version":5,"settings":{"syncRelayUrl":"https://43.155.231.14:54843"}}`)
	bareSealed, err := enc.Seal(bareRaw)
	if err != nil {
		t.Fatalf("seal bare legacy vault: %v", err)
	}
	if err := os.WriteFile(barePath, bareSealed, 0o600); err != nil {
		t.Fatal(err)
	}
	stBare, err := Open(barePath, nil)
	if err != nil {
		t.Fatalf("Open bare legacy vault: %v", err)
	}
	defer stBare.Close()
	if stBare.LockState().SchemaVersion != 6 {
		t.Fatalf("expected schemaVersion=6, got %d", stBare.LockState().SchemaVersion)
	}
	if got := stBare.GetSettings().SyncRelayURL; got != "" {
		t.Fatalf("expected Settings.SyncRelayURL cleared, got %q", got)
	}
	if custom, err := stBare.SyncKeyStore().GetCustomRelay(); err != nil || custom != nil {
		t.Fatalf("expected nil CustomRelay for legacy bare URL, got %+v err=%v", custom, err)
	}
	if unlocked, err := stBare.SyncKeyStore().IsOfficialRelayUnlocked(); err != nil || unlocked {
		t.Fatalf("expected OfficialRelayUnlocked=false on legacy vault, got %v err=%v", unlocked, err)
	}

	// 2. Legacy v5 vault with valid synctool://relay URI -> migrates to Sync.CustomRelay and clears Settings.SyncRelayURL.
	validPin := strings.Repeat("a1", 32)
	validKey := "custom_access_key_with_at_least_32_characters_xyz"
	validURI := fmt.Sprintf("synctool://relay?v=1&u=https%%3A%%2F%%2F198.51.100.7%%3A54843&pin=%s#k=%s", validPin, validKey)
	uriPath := filepath.Join(testTempDir(t), "legacy_uri.gsv")
	uriRaw, _ := json.Marshal(map[string]any{
		"version":  5,
		"settings": map[string]any{"syncRelayUrl": validURI},
	})
	uriSealed, err := enc.Seal(uriRaw)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(uriPath, uriSealed, 0o600); err != nil {
		t.Fatal(err)
	}
	stURI, err := Open(uriPath, nil)
	if err != nil {
		t.Fatalf("Open valid URI legacy vault: %v", err)
	}
	defer stURI.Close()
	if stURI.GetSettings().SyncRelayURL != "" {
		t.Fatalf("expected Settings.SyncRelayURL cleared after migration")
	}
	migrated, err := stURI.SyncKeyStore().GetCustomRelay()
	if err != nil || migrated == nil || migrated.Endpoint != "https://198.51.100.7:54843" || migrated.AccessKey != validKey || migrated.SPKISHA256 != validPin {
		t.Fatalf("unexpected migrated CustomRelay: %+v err=%v", migrated, err)
	}

	// SaveSettings must never persist SyncRelayURL in plaintext settings.
	cfg := stURI.GetSettings()
	cfg.SyncRelayURL = validURI
	savedCfg, err := stURI.SaveSettings(cfg)
	if err != nil || savedCfg.SyncRelayURL != "" || stURI.GetSettings().SyncRelayURL != "" {
		t.Fatalf("SaveSettings must strip SyncRelayURL: saved=%+v err=%v", savedCfg, err)
	}
}

func TestVaultSyncKeyStorePersistenceOverwriteSafetyAndLockWipe(t *testing.T) {
	vp := filepath.Join(testTempDir(t), "vault.gsv")
	store, err := Open(vp, nil)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	defer store.Close()
	ks := store.SyncKeyStore()

	seed1, err := ks.LoadOrCreateMasterSeed()
	if err != nil {
		t.Fatalf("LoadOrCreateMasterSeed failed: %v", err)
	}
	seed2, err := ks.LoadOrCreateMasterSeed()
	if err != nil || seed1 != seed2 {
		t.Fatalf("expected deterministic master seed across calls")
	}
	if err := ks.SetLocalLabel("  Office-Workstation  "); err != nil {
		t.Fatalf("SetLocalLabel failed: %v", err)
	}
	if unlocked, err := ks.IsOfficialRelayUnlocked(); err != nil || unlocked {
		t.Fatalf("expected default OfficialRelayUnlocked=false, got %v err=%v", unlocked, err)
	}
	if err := ks.SetOfficialRelayUnlocked(true); err != nil {
		t.Fatalf("SetOfficialRelayUnlocked(true) failed: %v", err)
	}

	customProf, err := envelope.ParseRelayURI("synctool://relay?v=1&u=https%3A%2F%2F203.0.113.9%3A54843&pin=" + strings.Repeat("b2", 32) + "#k=" + strings.Repeat("K", 43))
	if err != nil {
		t.Fatalf("ParseRelayURI failed: %v", err)
	}
	if err := ks.SaveRelayProfile(*customProf); err != nil {
		t.Fatalf("SaveRelayProfile failed: %v", err)
	}

	card := envelope.DeviceCard{
		DeviceID:             strings.Repeat("ab", 16),
		Label:                "Pixel-9-Pro",
		Platform:             "android",
		SignPK:               strings.Repeat("S", 43),
		KEMPK:                strings.Repeat("M", 43),
		IssuedAt:             1700000000,
		CardSig:              strings.Repeat("C", 86),
		RelayID:              customProf.RelayID,
		MailboxID:            strings.Repeat("ef", 16),
		OutboundDepositToken: "super_secret_deposit_token_0123456789abcdef",
		InboundTokenID:       "dt_1122334455667788",
		InboundTokenHash:     strings.Repeat("9", 64),
		PairedAt:             1700000100,
	}
	if err := ks.PutDevice(card); err != nil {
		t.Fatalf("PutDevice failed: %v", err)
	}
	if err := ks.AddPendingTokenDelete("dt_revoked_01"); err != nil {
		t.Fatalf("AddPendingTokenDelete failed: %v", err)
	}
	if err := ks.MarkSeenMsgID(strings.Repeat("12", 16), 1700000200, time.Now().Unix()); err != nil {
		t.Fatalf("MarkSeenMsgID failed: %v", err)
	}

	// RAM-only ManifestCache & Checkpoints must NOT be written into vault.gsv JSON.
	if err := ks.PutCachedManifest(envelope.CachedManifestEntry{
		ItemID: "item-ram-only",
		Manifest: envelope.Manifest{
			EnvelopeVersion: 1,
			MsgID:           strings.Repeat("34", 16),
			AppID:           "com.yellowdking.gravityssh",
			Schema:          "gravityssh.vault.v1",
			InlinePayload:   map[string]any{"ramMarker": "RAM_ONLY_SENTINEL"},
		},
	}); err != nil {
		t.Fatalf("PutCachedManifest failed: %v", err)
	}
	if err := ks.PutCheckpoint(envelope.TransferCheckpoint{
		Direction:   "recv",
		MsgID:       strings.Repeat("34", 16),
		PartID:      1,
		NextTxIdx:   3,
		UploadToken: "RAM_UPLOAD_TOKEN_SENTINEL",
		ExpiresAt:   time.Now().Add(time.Hour).Unix(),
	}); err != nil {
		t.Fatalf("PutCheckpoint failed: %v", err)
	}

	// Concurrent race exercise on VaultSyncKeyStore.
	var wg sync.WaitGroup
	for g := 0; g < 4; g++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			_, _ = ks.GetLocalLabel()
			_, _ = ks.ListDevices()
			_, _ = ks.HasSeenMsgID(strings.Repeat("12", 16))
			_, _ = ks.GetCachedManifest("item-ram-only")
			_ = ks.PutCheckpoint(envelope.TransferCheckpoint{
				Direction: "recv",
				MsgID:     fmt.Sprintf("%032x", idx+100),
				PartID:    1,
				NextTxIdx: idx,
				ExpiresAt: time.Now().Add(time.Minute).Unix(),
			})
		}(g)
	}
	wg.Wait()

	// ExportSyncBundle must NEVER export VaultData.Sync.
	exported, err := store.ExportSyncBundle("PC")
	if err != nil {
		t.Fatalf("ExportSyncBundle failed: %v", err)
	}
	expJSON, _ := json.Marshal(exported)
	for _, secret := range []string{"super_secret_deposit_token", strings.Repeat("K", 43), "dt_revoked_01"} {
		if bytes.Contains(expJSON, []byte(secret)) {
			t.Fatalf("ExportSyncBundle leaked sync secret %q!", secret)
		}
	}

	// ImportSyncBundle("overwrite") MUST preserve VaultData.Sync completely intact!
	overwriteBundle := models.SyncBundle{
		SchemaVersion:  1,
		SourcePlatform: "android",
		SourceDevice:   "Phone",
		Servers:        []models.ServerConfig{{ID: "ow-1", Name: "OnlySrv", Host: "10.9.9.9", Port: 22, Username: "root"}},
	}
	if _, err := store.ImportSyncBundle(overwriteBundle, "overwrite"); err != nil {
		t.Fatalf("ImportSyncBundle overwrite failed: %v", err)
	}
	gotSeedAfterOW, err := ks.LoadOrCreateMasterSeed()
	if err != nil || gotSeedAfterOW != seed1 {
		t.Fatalf("overwrite wiped MasterSeed!")
	}
	devsAfterOW, err := ks.ListDevices()
	if err != nil || len(devsAfterOW) != 1 || devsAfterOW[0].OutboundDepositToken != card.OutboundDepositToken {
		t.Fatalf("overwrite wiped paired devices: %+v err=%v", devsAfterOW, err)
	}
	relAfterOW, err := ks.GetCustomRelay()
	if err != nil || relAfterOW == nil || relAfterOW.AccessKey != customProf.AccessKey {
		t.Fatalf("overwrite wiped CustomRelay: %+v err=%v", relAfterOW, err)
	}
	pendAfterOW, err := ks.ListPendingTokenDeletes()
	if err != nil || len(pendAfterOW) != 1 || pendAfterOW[0] != "dt_revoked_01" {
		t.Fatalf("overwrite wiped PendingTokenDeletes: %+v err=%v", pendAfterOW, err)
	}
	seenAfterOW, err := ks.HasSeenMsgID(strings.Repeat("12", 16))
	if err != nil || !seenAfterOW {
		t.Fatalf("overwrite wiped SeenMsgs")
	}
	unlockedAfterOW, err := ks.IsOfficialRelayUnlocked()
	if err != nil || !unlockedAfterOW {
		t.Fatalf("overwrite wiped OfficialRelayUnlocked: %v err=%v", unlockedAfterOW, err)
	}

	// Verify disk file is encrypted and contains zero plaintext sync secrets.
	diskBytes, err := os.ReadFile(vp)
	if err != nil {
		t.Fatal(err)
	}
	for _, needle := range []string{
		"super_secret_deposit_token",
		strings.Repeat("K", 43),
		"Pixel-9-Pro",
		"RAM_ONLY_SENTINEL",
		"RAM_UPLOAD_TOKEN_SENTINEL",
	} {
		if bytes.Contains(diskBytes, []byte(needle)) {
			t.Fatalf("plaintext sync secret %q leaked to disk!", needle)
		}
	}

	// Set password -> Lock() -> verify all in-memory secrets & RAM caches are wiped and KeyStore rejects calls!
	if err := store.SetPassword("", "sync-lock-pw"); err != nil {
		t.Fatalf("SetPassword failed: %v", err)
	}
	if err := store.Lock(); err != nil {
		t.Fatalf("Lock failed: %v", err)
	}
	store.mu.RLock()
	if store.data.Sync.MasterSeedB64U != "" || store.data.Sync.OfficialRelayUnlocked || store.data.Sync.CustomRelay != nil || len(store.data.Sync.Devices) != 0 {
		store.mu.RUnlock()
		t.Fatalf("clearVaultDataSecrets failed to zero Sync secrets on Lock: %+v", store.data.Sync)
	}
	store.mu.RUnlock()

	if _, err := ks.LoadOrCreateMasterSeed(); !envelope.IsCode(err, envelope.ErrCodeKeystoreError) {
		t.Fatalf("expected ERR_KEYSTORE_ERROR while locked, got %v", err)
	}
	if _, err := ks.ListDevices(); !envelope.IsCode(err, envelope.ErrCodeKeystoreError) {
		t.Fatalf("expected ERR_KEYSTORE_ERROR on ListDevices while locked, got %v", err)
	}
	if _, err := ks.GetCachedManifest("item-ram-only"); !envelope.IsCode(err, envelope.ErrCodeKeystoreError) {
		t.Fatalf("expected ERR_KEYSTORE_ERROR on GetCachedManifest while locked, got %v", err)
	}

	// Unlock() restores persisted Sync state, while RAM-only caches were wiped cleanly!
	if err := store.Unlock("sync-lock-pw"); err != nil {
		t.Fatalf("Unlock failed: %v", err)
	}
	if cm, err := ks.GetCachedManifest("item-ram-only"); err != nil || cm != nil {
		t.Fatalf("expected RAM ManifestCache wiped across Lock/Unlock, got %+v err=%v", cm, err)
	}
	if cp, err := ks.GetCheckpoint("recv", strings.Repeat("34", 16), 1); err != nil || cp != nil {
		t.Fatalf("expected RAM Checkpoints wiped across Lock/Unlock, got %+v err=%v", cp, err)
	}
	restoredSeed, err := ks.LoadOrCreateMasterSeed()
	if err != nil || restoredSeed != seed1 {
		t.Fatalf("expected MasterSeed restored on Unlock, err=%v", err)
	}
	restoredLbl, _ := ks.GetLocalLabel()
	if restoredLbl != "Office-Workstation" {
		t.Fatalf("expected LocalLabel restored, got %q", restoredLbl)
	}
	if unlockedAfterUnlock, err := ks.IsOfficialRelayUnlocked(); err != nil || !unlockedAfterUnlock {
		t.Fatalf("expected OfficialRelayUnlocked restored on Unlock, got %v err=%v", unlockedAfterUnlock, err)
	}
	if err := ks.RemovePendingTokenDelete("dt_revoked_01"); err != nil {
		t.Fatalf("RemovePendingTokenDelete failed: %v", err)
	}
	if list, _ := ks.ListPendingTokenDeletes(); len(list) != 0 {
		t.Fatalf("expected empty PendingTokenDeletes after remove, got %+v", list)
	}
	_ = store.Close()
}

func TestSeenMsgsPruningAdvancesReplayWatermark(t *testing.T) {
	store, err := Open(filepath.Join(testTempDir(t), "vault.gsv"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	ks := store.SyncKeyStore()

	oldSeen := time.Now().Unix() - int64(40*86400)
	// Seed 4,096 old entries directly so we test pruning deterministically in <5ms.
	store.mu.Lock()
	for i := 0; i < envelope.DefaultSeenMsgMinEntries; i++ {
		id := fmt.Sprintf("%032x", i+1)
		store.data.Sync.SeenMsgs[id] = envelope.SeenMsgEntry{
			MsgID:     id,
			CreatedAt: int64(1000 + i),
			SeenAt:    oldSeen,
		}
	}
	store.mu.Unlock()

	// Adding 1 fresh entry pushes len > 4096 and evicts the oldest expired entry, advancing ReplayWatermarkTS.
	freshID := strings.Repeat("ff", 16)
	now := time.Now().Unix()
	if err := ks.MarkSeenMsgID(freshID, now, now); err != nil {
		t.Fatalf("MarkSeenMsgID failed: %v", err)
	}
	wm, err := ks.GetReplayWatermark()
	if err != nil || wm < 1000 {
		t.Fatalf("expected ReplayWatermarkTS >= 1000 after eviction, got %d err=%v", wm, err)
	}
	if ok, _ := ks.HasSeenMsgID(freshID); !ok {
		t.Fatal("expected fresh msg_id retained")
	}
}

func TestV050MinSeenAtCacheEvictionConsistencyAndDeviceCardFields(t *testing.T) {
	vp := filepath.Join(testTempDir(t), "v050_vault.gsv")
	store, err := Open(vp, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	ks := store.SyncKeyStore()

	// 1. Verify v0.5.0 DeviceCard fields (RelayOrigin, InboundTokenHash, PendingTokenDelete) & ListAllDevices.
	activeCard := envelope.DeviceCard{
		DeviceID:             strings.Repeat("a1", 16),
		Label:                "MacBook-Pro",
		Platform:             "macos",
		SignPK:               strings.Repeat("S", 43),
		KEMPK:                strings.Repeat("K", 43),
		IssuedAt:             1710000000,
		CardSig:              strings.Repeat("C", 86),
		RelayOrigin:          "https://43.155.231.14:54843",
		RelayID:              "rel_official",
		MailboxID:            strings.Repeat("b2", 16),
		OutboundDepositToken: "dep_tok_active",
		InboundTokenID:       "dt_active_01",
		InboundTokenHash:     strings.Repeat("d", 64),
		PendingTokenDelete:   false,
		PairedAt:             1710000010,
		Revoked:              false,
	}
	tombstoneCard := envelope.DeviceCard{
		DeviceID:           strings.Repeat("c3", 16),
		Label:              "Old-Android",
		Platform:           "android",
		SignPK:             strings.Repeat("T", 43),
		KEMPK:              strings.Repeat("M", 43),
		IssuedAt:           1710000020,
		CardSig:            strings.Repeat("D", 86),
		RelayOrigin:        "https://198.51.100.7:54843",
		RelayID:            "rel_custom",
		InboundTokenID:     "dt_revoked_99",
		InboundTokenHash:   strings.Repeat("e", 64),
		PendingTokenDelete: true,
		PairedAt:           1710000030,
		Revoked:            true,
	}
	if err := ks.PutDevice(activeCard); err != nil {
		t.Fatalf("PutDevice active failed: %v", err)
	}
	if err := ks.PutDevice(tombstoneCard); err != nil {
		t.Fatalf("PutDevice tombstone failed: %v", err)
	}

	// Verify CachedManifestEntry.ManifestSHA256 preservation & expiry pruning.
	now := time.Now().Unix()
	if err := ks.PutCachedManifest(envelope.CachedManifestEntry{
		ItemID:         "itm_v050",
		CachedAt:       now,
		ExpiresAt:      now + 3600,
		ManifestSHA256: strings.Repeat("7", 64),
		Manifest: envelope.Manifest{
			EnvelopeVersion: 1,
			MsgID:           strings.Repeat("5", 32),
			AppID:           "com.yellowdking.gravityssh",
			Schema:          "gravityssh.vault.v1",
		},
	}); err != nil {
		t.Fatalf("PutCachedManifest failed: %v", err)
	}
	if err := ks.PutCachedManifest(envelope.CachedManifestEntry{
		ItemID:    "itm_expired",
		CachedAt:  now - 200,
		ExpiresAt: now - 10,
	}); err != nil {
		t.Fatalf("PutCachedManifest expired failed: %v", err)
	}
	if gotCM, err := ks.GetCachedManifest("itm_v050"); err != nil || gotCM == nil || gotCM.ManifestSHA256 != strings.Repeat("7", 64) {
		t.Fatalf("expected ManifestSHA256 preserved, got %+v err=%v", gotCM, err)
	}
	if expCM, err := ks.GetCachedManifest("itm_expired"); err != nil || expCM != nil {
		t.Fatalf("expected expired cached manifest pruned, got %+v err=%v", expCM, err)
	}

	// 2. Verify MinSeenAtCache tracking on single insert, lower timestamp, and overwrite of minimum.
	id0 := fmt.Sprintf("%032x", 1)
	if err := ks.MarkSeenMsgID(id0, 500, now-100); err != nil {
		t.Fatal(err)
	}
	ks.ramMu.Lock()
	if !ks.hasMinSeenAt || ks.minSeenAtCache != now-100 {
		ks.ramMu.Unlock()
		t.Fatalf("expected minSeenAtCache=%d hasMinSeenAt=true, got %d/%v", now-100, ks.minSeenAtCache, ks.hasMinSeenAt)
	}
	ks.ramMu.Unlock()

	// Updating id0 (the current minimum) to a newer SeenAt invalidates hasMinSeenAt cleanly.
	if err := ks.MarkSeenMsgID(id0, 500, now-20); err != nil {
		t.Fatal(err)
	}
	ks.ramMu.Lock()
	if ks.hasMinSeenAt {
		ks.ramMu.Unlock()
		t.Fatal("expected hasMinSeenAt invalidated when overwriting min entry with larger SeenAt")
	}
	ks.ramMu.Unlock()

	// Close & reopen to verify DeviceCard v0.5.0 fields persist across encrypted disk round-trip and cache resets on load.
	if err := store.Close(); err != nil {
		t.Fatal(err)
	}
	store2, err := Open(vp, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer store2.Close()
	ks2 := store2.SyncKeyStore()

	visibleDevs, err := ks2.ListDevices()
	if err != nil || len(visibleDevs) != 1 || visibleDevs[0].DeviceID != activeCard.DeviceID {
		t.Fatalf("ListDevices mismatch: %+v err=%v", visibleDevs, err)
	}
	if visibleDevs[0].RelayOrigin != activeCard.RelayOrigin || visibleDevs[0].InboundTokenHash != activeCard.InboundTokenHash || visibleDevs[0].PendingTokenDelete {
		t.Fatalf("activeCard v0.5.0 fields lost after reopen: %+v", visibleDevs[0])
	}
	allDevs, err := ks2.ListAllDevices()
	if err != nil || len(allDevs) != 2 {
		t.Fatalf("expected ListAllDevices=2 (including tombstoned card), got %+v err=%v", allDevs, err)
	}
	gotTomb, err := ks2.GetDevice(tombstoneCard.DeviceID)
	if err != nil || gotTomb == nil || !gotTomb.Revoked || !gotTomb.PendingTokenDelete ||
		gotTomb.RelayOrigin != tombstoneCard.RelayOrigin || gotTomb.InboundTokenHash != tombstoneCard.InboundTokenHash {
		t.Fatalf("tombstoneCard v0.5.0 fields lost after reopen: %+v err=%v", gotTomb, err)
	}

	// 3. Seed 65,536 fresh entries in RAM (within 30d window) with deterministic tie-breaker on oldest SeenAt,
	// then verify O(1) cache population (<=65536) and overMax==1 single-victim eviction (65537 -> 65536).
	baseSeen := now - 7200
	store2.mu.Lock()
	store2.data.Sync.SeenMsgs = make(map[string]envelope.SeenMsgEntry, envelope.DefaultSeenMsgMaxEntries)
	// Two entries share the minimum SeenAt=baseSeen, differing in CreatedAt (2000 vs 2005); CreatedAt=2000 must be evicted first!
	tieVictimID := strings.Repeat("00", 15) + "02"
	tieSurvivorID := strings.Repeat("00", 15) + "01"
	store2.data.Sync.SeenMsgs[tieVictimID] = envelope.SeenMsgEntry{
		MsgID:     tieVictimID,
		CreatedAt: 2000,
		SeenAt:    baseSeen,
	}
	store2.data.Sync.SeenMsgs[tieSurvivorID] = envelope.SeenMsgEntry{
		MsgID:     tieSurvivorID,
		CreatedAt: 2005,
		SeenAt:    baseSeen,
	}
	for i := 2; i < envelope.DefaultSeenMsgMaxEntries-1; i++ {
		const hexDigits = "0123456789abcdef"
		id := strings.Repeat("1", 24) + string([]byte{
			hexDigits[(i>>28)&0xf], hexDigits[(i>>24)&0xf],
			hexDigits[(i>>20)&0xf], hexDigits[(i>>16)&0xf],
			hexDigits[(i>>12)&0xf], hexDigits[(i>>8)&0xf],
			hexDigits[(i>>4)&0xf], hexDigits[i&0xf],
		})
		store2.data.Sync.SeenMsgs[id] = envelope.SeenMsgEntry{
			MsgID:     id,
			CreatedAt: int64(3000 + i),
			SeenAt:    baseSeen + 10 + int64(i),
		}
	}
	store2.mu.Unlock()

	// Entry #65536 (overMax == 0): populates minSeenAtCache = baseSeen without evicting anything.
	fillID := strings.Repeat("aa", 16)
	if err := ks2.MarkSeenMsgID(fillID, now, now); err != nil {
		t.Fatalf("MarkSeenMsgID #65536 failed: %v", err)
	}
	ks2.ramMu.Lock()
	gotMin65536, gotHas65536 := ks2.minSeenAtCache, ks2.hasMinSeenAt
	ks2.ramMu.Unlock()
	if !gotHas65536 || gotMin65536 != baseSeen {
		t.Fatalf("expected minSeenAtCache=%d after #65536, got %d (has=%v)", baseSeen, gotMin65536, gotHas65536)
	}
	if wm, _ := ks2.GetReplayWatermark(); wm != 0 {
		t.Fatalf("expected ReplayWatermarkTS=0 at exact cap 65536, got %d", wm)
	}

	// Entry #65537 (overMax == 1): evicts tieVictimID (CreatedAt=2000), keeps tieSurvivorID (SeenAt=baseSeen, CreatedAt=2005),
	// sets ReplayWatermarkTS=2000 and keeps minSeenAtCache=baseSeen!
	overflow1 := strings.Repeat("bb", 16)
	if err := ks2.MarkSeenMsgID(overflow1, now, now); err != nil {
		t.Fatalf("MarkSeenMsgID #65537 failed: %v", err)
	}
	if seen, _ := ks2.HasSeenMsgID(tieVictimID); seen {
		t.Fatal("expected tieVictimID (CreatedAt=2000) to be evicted first")
	}
	if seen, _ := ks2.HasSeenMsgID(tieSurvivorID); !seen {
		t.Fatal("expected tieSurvivorID (CreatedAt=2005) to remain")
	}
	if wm, _ := ks2.GetReplayWatermark(); wm != 2000 {
		t.Fatalf("expected ReplayWatermarkTS=2000, got %d", wm)
	}
	ks2.ramMu.Lock()
	if !ks2.hasMinSeenAt || ks2.minSeenAtCache != baseSeen {
		ks2.ramMu.Unlock()
		t.Fatalf("expected secondSeen=%d retained after tie eviction, got %d/%v", baseSeen, ks2.minSeenAtCache, ks2.hasMinSeenAt)
	}
	ks2.ramMu.Unlock()

	// Next overflow evicts tieSurvivorID (CreatedAt=2005) and advances minSeenAtCache to baseSeen+12 (i=2)!
	overflow2 := strings.Repeat("cc", 16)
	if err := ks2.MarkSeenMsgID(overflow2, now, now); err != nil {
		t.Fatalf("MarkSeenMsgID #65538 failed: %v", err)
	}
	if wm, _ := ks2.GetReplayWatermark(); wm != 2005 {
		t.Fatalf("expected ReplayWatermarkTS=2005, got %d", wm)
	}
	ks2.ramMu.Lock()
	if !ks2.hasMinSeenAt || ks2.minSeenAtCache != baseSeen+12 {
		ks2.ramMu.Unlock()
		t.Fatalf("expected minSeenAtCache=%d after second eviction, got %d/%v", baseSeen+12, ks2.minSeenAtCache, ks2.hasMinSeenAt)
	}
	ks2.ramMu.Unlock()

	// ClearRAMCaches / LockBiometric resets minSeenAtCache & hasMinSeenAt cleanly.
	if err := store2.LockBiometric(); err != nil {
		t.Fatalf("LockBiometric failed: %v", err)
	}
	ks2.ramMu.Lock()
	clearedOK := !ks2.hasMinSeenAt && ks2.minSeenAtCache == 0 && ks2.seenMsgCountCache == 0
	ks2.ramMu.Unlock()
	if !clearedOK {
		t.Fatal("expected LockBiometric/ClearRAMCaches to reset minSeenAtCache & hasMinSeenAt")
	}
}

func TestDeleteSSHKeyDowngradesAuthBothAndMacAppBundlePathGuard(t *testing.T) {
	// WIN-P1-2: DeleteSSHKey downgrades AuthBoth -> AuthPassword when Password != "".
	store, err := Open(filepath.Join(testTempDir(t), "vault.gsv"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()

	pemStr, _, err := sshkey.GenerateKeyPair("ed25519", "k@test", "")
	if err != nil {
		t.Fatal(err)
	}
	keyMeta, err := store.ImportSSHKey("MyKey", pemStr, "", "")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := store.SaveServer(models.ServerSaveRequest{
		Name:     "DualAuth",
		Host:     "10.0.0.50",
		Port:     22,
		Username: "root",
		AuthType: models.AuthBoth,
		Password: "keep-my-password",
		SSHKeyID: keyMeta.ID,
		JumpHost: models.JumpSaveReq{
			Mode:     models.JumpCustom,
			Host:     "10.0.0.1",
			Port:     22,
			Username: "bastion",
			AuthType: models.AuthBoth,
			Password: "keep-jump-password",
			SSHKeyID: keyMeta.ID,
		},
	})
	if err != nil {
		t.Fatalf("SaveServer failed: %v", err)
	}
	if err := store.DeleteSSHKey(keyMeta.ID); err != nil {
		t.Fatalf("DeleteSSHKey failed: %v", err)
	}
	gotSrv, err := store.GetServerInternal(srv.ID)
	if err != nil {
		t.Fatal(err)
	}
	if gotSrv.SSHKeyID != "" || gotSrv.AuthType != models.AuthPassword || gotSrv.Password != "keep-my-password" {
		t.Fatalf("expected Server AuthBoth downgraded to AuthPassword with password intact, got %+v", gotSrv)
	}
	if gotSrv.JumpHost.SSHKeyID != "" || gotSrv.JumpHost.AuthType != models.AuthPassword || gotSrv.JumpHost.Password != "keep-jump-password" {
		t.Fatalf("expected JumpHost AuthBoth downgraded to AuthPassword with password intact, got %+v", gotSrv.JumpHost)
	}

	// WIN-P1-3: macOS .app/Contents/MacOS must skip portable exeDir/gsshconfig to preserve Gatekeeper signature.
	macBundleExeDir := filepath.Join(testTempDir(t), "GravitySSH.app", "Contents", "MacOS")
	if err := os.MkdirAll(macBundleExeDir, 0o755); err != nil {
		t.Fatal(err)
	}
	macAppSupport := filepath.Join(testTempDir(t), "Library", "Application Support")
	resolvedMac, err := resolveDefaultVaultPathForOS("darwin", macBundleExeDir, macAppSupport)
	wantMac := filepath.Join(macAppSupport, "GravitySSH", "gsshconfig", "vault.gsv")
	if err != nil || resolvedMac != wantMac {
		t.Fatalf("expected macOS .app bundle to resolve to %q, got (%q, %v)", wantMac, resolvedMac, err)
	}
	if _, statErr := os.Stat(filepath.Join(macBundleExeDir, "gsshconfig")); !os.IsNotExist(statErr) {
		t.Fatal("must NEVER create gsshconfig inside GravitySSH.app/Contents/MacOS!")
	}
}
