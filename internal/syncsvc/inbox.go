package syncsvc

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/vault"
	"github.com/yellowdking/synctool/sdk/go/client"
	synccrypto "github.com/yellowdking/synctool/sdk/go/crypto"
	"github.com/yellowdking/synctool/sdk/go/envelope"
)

// ListInbox lists Phase-1 Manifest summaries in this device's Mode B mailbox without downloading blobs.
func (m *Manager) ListInbox(ctx context.Context, store *vault.Store) ([]models.SyncInboxItem, error) {
	if store == nil || store.IsLocked() {
		return nil, errors.New("保险库已锁定，请先解锁")
	}
	_, mode, rErr := ResolveActiveRelay(store.SyncKeyStore())
	if rErr != nil {
		return nil, FormatSyncError(rErr)
	}
	if mode == "disabled" {
		return []models.SyncInboxItem{}, nil
	}
	cli, _, _, err := m.getOrCreateClient(store)
	if err != nil {
		return nil, FormatSyncError(err)
	}
	reqCtx, cancel := context.WithTimeout(ctx, defaultControlTimeout)
	defer cancel()

	previews, err := cli.ListInbox(reqCtx, AppID)
	if err != nil {
		if envelope.IsCode(err, envelope.ErrCodeSpoolDisabled) {
			return []models.SyncInboxItem{}, nil
		}
		return nil, FormatSyncError(err)
	}

	ks := store.SyncKeyStore()
	out := make([]models.SyncInboxItem, 0, len(previews))
	for _, pv := range previews {
		item := models.SyncInboxItem{
			ItemID:         pv.ItemID,
			MsgID:          pv.Manifest.MsgID,
			SenderDeviceID: pv.Manifest.Sender.DeviceID,
			SenderLabel:    pv.Manifest.Sender.Label,
			SenderPlatform: pv.Manifest.Sender.Platform,
			CreatedAt:      pv.CreatedAt,
			ExpiresAt:      pv.ExpiresAt,
			TotalBytes:     pv.TotalBytes,
		}
		if card, _ := ks.GetDevice(pv.Manifest.Sender.DeviceID); card != nil && !card.Revoked {
			if strings.TrimSpace(card.Label) != "" {
				item.SenderLabel = card.Label
			}
			if strings.TrimSpace(card.Platform) != "" {
				item.SenderPlatform = card.Platform
			}
		} else {
			item.PairingBroken = true
		}
		if pv.Manifest.Schema != Schema {
			item.ErrorMessage = "不支持的数据格式"
		} else {
			sc, kc, shc, tc, _, plat, dev := ParseManifestSummary(pv.Manifest)
			item.ServerCount = sc
			item.KeyCount = kc
			item.ShortcutCount = shc
			item.TemplateCount = tc
			if item.SenderPlatform == "" {
				item.SenderPlatform = plat
			}
			if item.SenderLabel == "" {
				item.SenderLabel = dev
			}
		}
		out = append(out, item)
	}
	return out, nil
}

// StartWatchInbox starts a background SSE/Long-Poll inbox watcher emitting "sync:inbox_updated".
func (m *Manager) StartWatchInbox(ctx context.Context, store *vault.Store) error {
	if store == nil || store.IsLocked() {
		return errors.New("保险库已锁定，请先解锁")
	}
	m.watchMu.Lock()
	if m.watchCancel != nil && m.watchStore == store && !m.watchPaused {
		m.watchDesired = true
		m.watchMu.Unlock()
		return nil
	}
	m.watchDesired = true
	m.watchPaused = false
	m.watchStore = store
	m.watchParentCtx = ctx
	m.watchMu.Unlock()

	prof, mode, rErr := ResolveActiveRelay(store.SyncKeyStore())
	if rErr != nil {
		return FormatSyncError(rErr)
	}
	if mode == "disabled" || prof == nil {
		m.watchMu.Lock()
		cancel := m.watchCancel
		m.watchSeq++
		m.watchCancel = nil
		m.watchMu.Unlock()
		if cancel != nil {
			cancel()
		}
		return nil
	}

	cli, _, _, err := m.getOrCreateClient(store)
	if err != nil {
		return FormatSyncError(err)
	}

	m.watchMu.Lock()
	if !m.watchDesired || m.watchPaused || m.watchStore != store || ctx.Err() != nil || store.IsLocked() {
		m.watchMu.Unlock()
		return nil
	}
	if m.watchCancel != nil && m.watchStore == store {
		m.watchMu.Unlock()
		return nil
	}
	if m.watchCancel != nil {
		m.watchCancel()
		m.watchCancel = nil
	}
	m.watchSeq++
	mySeq := m.watchSeq
	watchCtx, cancel := context.WithCancel(ctx)
	m.watchCancel = cancel
	m.watchStore = store
	m.watchParentCtx = ctx
	m.watchMu.Unlock()

	go func() {
		_ = cli.WatchInbox(watchCtx, func(ev client.InboxWatchEvent) error {
			if watchCtx.Err() != nil || store.IsLocked() {
				return context.Canceled
			}
			m.emitEvent("sync:inbox_updated", map[string]any{
				"itemId":     ev.ItemID,
				"totalBytes": ev.TotalBytes,
				"createdAt":  ev.CreatedAt,
				"expiresAt":  ev.ExpiresAt,
			})
			return nil
		})
		m.watchMu.Lock()
		if m.watchSeq == mySeq {
			m.watchCancel = nil
		}
		m.watchMu.Unlock()
	}()
	return nil
}

// StopWatchInbox cancels any running WatchInbox background stream and clears watchDesired.
func (m *Manager) StopWatchInbox() {
	m.watchMu.Lock()
	cancel := m.watchCancel
	m.watchSeq++
	m.watchDesired = false
	m.watchPaused = false
	m.watchCancel = nil
	m.watchStore = nil
	m.watchParentCtx = nil
	m.watchMu.Unlock()
	if cancel != nil {
		cancel()
	}
}

// PauseWatchInbox temporarily cancels the active WatchInbox stream while preserving watchDesired.
func (m *Manager) PauseWatchInbox() {
	m.watchMu.Lock()
	cancel := m.watchCancel
	m.watchSeq++
	m.watchPaused = true
	m.watchCancel = nil
	m.watchMu.Unlock()
	if cancel != nil {
		cancel()
	}
}

// ResumeWatchInbox restores WatchInbox if it was desired before suspension.
func (m *Manager) ResumeWatchInbox() {
	m.watchMu.Lock()
	shouldStart := m.watchDesired && m.watchStore != nil && m.watchParentCtx != nil && m.watchCancel == nil
	m.watchPaused = false
	store := m.watchStore
	parentCtx := m.watchParentCtx
	m.watchMu.Unlock()

	if shouldStart && parentCtx.Err() == nil && !store.IsLocked() {
		_ = m.StartWatchInbox(parentCtx, store)
	}
}

// RestartWatchInboxIfDesired forces a clean WatchInbox restart when desired and active.
func (m *Manager) RestartWatchInboxIfDesired() {
	m.watchMu.Lock()
	cancel := m.watchCancel
	m.watchSeq++
	m.watchCancel = nil
	shouldStart := m.watchDesired && !m.watchPaused && m.watchStore != nil && m.watchParentCtx != nil
	store := m.watchStore
	parentCtx := m.watchParentCtx
	m.watchMu.Unlock()
	if cancel != nil {
		cancel()
	}
	if shouldStart && parentCtx.Err() == nil && !store.IsLocked() {
		_ = m.StartWatchInbox(parentCtx, store)
	}
}

func (m *Manager) pauseWatchForRestart(store *vault.Store) (bool, context.Context) {
	m.watchMu.Lock()
	shouldRestart := m.watchDesired && !m.watchPaused && m.watchStore == store
	parentCtx := m.watchParentCtx
	cancel := m.watchCancel
	m.watchSeq++
	m.watchCancel = nil
	m.watchMu.Unlock()
	if cancel != nil {
		cancel()
	}
	return shouldRestart, parentCtx
}

// ApplyInboxItem downloads & verifies part_id=1 via FetchParcel, imports into vault.Store, and ACK-burns the relay item.
func (m *Manager) ApplyInboxItem(ctx context.Context, store *vault.Store, itemID, importMode string) (models.SyncImportSummary, error) {
	cleanID := strings.TrimSpace(itemID)
	if cleanID == "" {
		return models.SyncImportSummary{}, errors.New("收件箱条目 ID 不能为空")
	}
	cleanMode := strings.ToLower(strings.TrimSpace(importMode))
	if cleanMode == "" {
		cleanMode = "merge"
	}
	if cleanMode != "merge" && cleanMode != "overwrite" {
		return models.SyncImportSummary{}, errors.New("无效的导入模式，请选择安全合并或覆盖导入")
	}

	cli, _, _, err := m.getOrCreateClient(store)
	if err != nil {
		return models.SyncImportSummary{}, FormatSyncError(err)
	}

	fetchCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()

	var summary models.SyncImportSummary
	_, err = cli.FetchParcel(fetchCtx, cleanID, func(p envelope.ReceivedParcel) error {
		bundle, decErr := DecodeReceivedParcel(p)
		if decErr != nil {
			return decErr
		}
		defer ZeroSyncBundle(&bundle)
		sum, impErr := store.ImportSyncBundle(bundle, cleanMode)
		if impErr != nil {
			return impErr
		}
		summary = sum
		return nil
	}, client.ReceiveOptions{AppID: AppID})
	if err != nil {
		return models.SyncImportSummary{}, FormatSyncError(err)
	}
	return summary, nil
}

// DismissInboxItem physically burns an unwanted spool item via Ed25519-signed /ack without downloading blobs.
func (m *Manager) DismissInboxItem(ctx context.Context, store *vault.Store, itemID string) error {
	cleanID := strings.TrimSpace(itemID)
	if cleanID == "" {
		return errors.New("收件箱条目 ID 不能为空")
	}
	cli, prof, _, err := m.getOrCreateClient(store)
	if err != nil {
		return FormatSyncError(err)
	}
	ks := store.SyncKeyStore()
	seed, err := ks.LoadOrCreateMasterSeed()
	if err != nil {
		return FormatSyncError(err)
	}
	dk, err := synccrypto.DeriveDeviceKeys(seed[:])
	clear(seed[:])
	if err != nil {
		return FormatSyncError(err)
	}
	defer dk.Zero()
	mk, err := dk.DeriveMailboxKeys(prof.RelayID)
	if err != nil {
		return FormatSyncError(err)
	}
	defer mk.Zero()

	reqCtx, cancel := context.WithTimeout(ctx, defaultControlTimeout)
	defer cancel()

	if err := ackSpoolItemDirect(reqCtx, prof, mk.MailboxID, mk.AuthPriv, cleanID, cli.ClockOffsetSec()); err != nil {
		return FormatSyncError(err)
	}
	if cached, _ := ks.GetCachedManifest(cleanID); cached != nil && cached.Manifest.MsgID != "" {
		_ = ks.MarkSeenMsgID(cached.Manifest.MsgID, cached.Manifest.CreatedAt, time.Now().Unix())
	}
	_ = ks.DeleteCachedManifest(cleanID)
	return nil
}

// RevokeDevice performs 2-phase single-device revocation on VaultSyncKeyStore and the active relay.
func (m *Manager) RevokeDevice(ctx context.Context, store *vault.Store, deviceID string) error {
	if store == nil || store.IsLocked() {
		return errors.New("保险库已锁定，请先解锁")
	}
	id := strings.ToLower(strings.TrimSpace(deviceID))
	if id == "" {
		return errors.New("设备 ID 不能为空")
	}
	ks := store.SyncKeyStore()
	_, mode, rErr := ResolveActiveRelay(ks)
	if rErr != nil {
		return FormatSyncError(rErr)
	}
	if mode == "disabled" {
		card, err := ks.GetDevice(id)
		if err != nil {
			return FormatSyncError(err)
		}
		if card == nil {
			return nil
		}
		if strings.TrimSpace(card.InboundTokenID) != "" {
			_ = ks.AddPendingTokenDelete(card.InboundTokenID)
			card.Revoked = true
			card.PendingTokenDelete = true
			card.OutboundDepositToken = ""
			return FormatSyncError(ks.PutDevice(*card))
		}
		return FormatSyncError(ks.DeleteDevice(id))
	}
	cli, _, _, err := m.getOrCreateClient(store)
	if err != nil {
		return FormatSyncError(err)
	}
	reqCtx, cancel := context.WithTimeout(ctx, defaultControlTimeout)
	defer cancel()
	if err := cli.RevokeDevice(reqCtx, id); err != nil {
		return FormatSyncError(err)
	}
	return nil
}
