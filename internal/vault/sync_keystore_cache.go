package vault

import (
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/synctool/sdk/go/envelope"
)

func (ks *VaultSyncKeyStore) PutDevice(card envelope.DeviceCard) error {
	card.DeviceID = strings.ToLower(strings.TrimSpace(card.DeviceID))
	if card.DeviceID == "" {
		return envelope.NewError(envelope.ErrCodeBadRequest, false, 0, "empty device_id", nil)
	}
	return ks.mutateSync(func(st *models.VaultSyncState) (bool, error) {
		st.Devices[card.DeviceID] = card
		return true, nil
	})
}

func (ks *VaultSyncKeyStore) DeleteDevice(deviceID string) error {
	id := strings.ToLower(strings.TrimSpace(deviceID))
	return ks.mutateSync(func(st *models.VaultSyncState) (bool, error) {
		if _, exists := st.Devices[id]; !exists {
			return false, nil
		}
		delete(st.Devices, id)
		return true, nil
	})
}

// AddPendingTokenDelete queues a superseded or revoked deposit token_id for 2-phase relay DELETE cleanup.
func (ks *VaultSyncKeyStore) AddPendingTokenDelete(tokenID string) error {
	tok := strings.TrimSpace(tokenID)
	if tok == "" {
		return nil
	}
	return ks.mutateSync(func(st *models.VaultSyncState) (bool, error) {
		if slices.Contains(st.PendingTokenDeletes, tok) {
			return false, nil
		}
		st.PendingTokenDeletes = append(st.PendingTokenDeletes, tok)
		return true, nil
	})
}

// ListPendingTokenDeletes returns queued deposit token_ids awaiting relay DELETE cleanup.
func (ks *VaultSyncKeyStore) ListPendingTokenDeletes() ([]string, error) {
	if ks == nil || ks.store == nil {
		return nil, envelope.NewError(envelope.ErrCodeKeystoreError, false, 0, "vault store is nil", nil)
	}
	ks.store.mu.RLock()
	defer ks.store.mu.RUnlock()
	if err := keystoreLockedOrClosedErr(ks.store.closed, ks.store.locked); err != nil {
		return nil, err
	}
	return append([]string(nil), ks.store.data.Sync.PendingTokenDeletes...), nil
}

// RemovePendingTokenDelete removes a cleaned-up deposit token_id from the pending queue.
func (ks *VaultSyncKeyStore) RemovePendingTokenDelete(tokenID string) error {
	tok := strings.TrimSpace(tokenID)
	if tok == "" {
		return nil
	}
	return ks.mutateSync(func(st *models.VaultSyncState) (bool, error) {
		idx := slices.Index(st.PendingTokenDeletes, tok)
		if idx < 0 {
			return false, nil
		}
		st.PendingTokenDeletes = slices.Delete(st.PendingTokenDeletes, idx, idx+1)
		return true, nil
	})
}

// GetReplayWatermark returns the highest CreatedAt timestamp evicted from SeenMsgs.
func (ks *VaultSyncKeyStore) GetReplayWatermark() (int64, error) {
	if ks == nil || ks.store == nil {
		return 0, envelope.NewError(envelope.ErrCodeKeystoreError, false, 0, "vault store is nil", nil)
	}
	ks.store.mu.RLock()
	defer ks.store.mu.RUnlock()
	if err := keystoreLockedOrClosedErr(ks.store.closed, ks.store.locked); err != nil {
		return 0, err
	}
	return ks.store.data.Sync.ReplayWatermarkTS, nil
}

func (ks *VaultSyncKeyStore) HasSeenMsgID(msgID string) (bool, error) {
	if ks == nil || ks.store == nil {
		return false, envelope.NewError(envelope.ErrCodeKeystoreError, false, 0, "vault store is nil", nil)
	}
	id := strings.ToLower(strings.TrimSpace(msgID))
	ks.store.mu.RLock()
	defer ks.store.mu.RUnlock()
	if err := keystoreLockedOrClosedErr(ks.store.closed, ks.store.locked); err != nil {
		return false, err
	}
	_, ok := ks.store.data.Sync.SeenMsgs[id]
	return ok, nil
}

func (ks *VaultSyncKeyStore) MarkSeenMsgID(msgID string, createdAt, seenAt int64) error {
	id := strings.ToLower(strings.TrimSpace(msgID))
	if id == "" {
		return nil
	}
	return ks.mutateSync(func(st *models.VaultSyncState) (bool, error) {
		st.SeenMsgs[id] = envelope.SeenMsgEntry{
			MsgID:     id,
			CreatedAt: createdAt,
			SeenAt:    seenAt,
		}
		if len(st.SeenMsgs) > envelope.DefaultSeenMsgMinEntries {
			cutoff := time.Now().Unix() - int64(envelope.DefaultSeenMsgRetentionDays*86400)
			entries := make([]envelope.SeenMsgEntry, 0, len(st.SeenMsgs))
			for _, e := range st.SeenMsgs {
				entries = append(entries, e)
			}
			sort.Slice(entries, func(i, j int) bool { return entries[i].SeenAt < entries[j].SeenAt })
			for _, e := range entries {
				needCapEvict := len(st.SeenMsgs) > envelope.DefaultSeenMsgMaxEntries
				if !needCapEvict && len(st.SeenMsgs) <= envelope.DefaultSeenMsgMinEntries {
					break
				}
				if needCapEvict || e.SeenAt < cutoff {
					if e.CreatedAt > st.ReplayWatermarkTS {
						st.ReplayWatermarkTS = e.CreatedAt
					}
					delete(st.SeenMsgs, e.MsgID)
				}
			}
		}
		return true, nil
	})
}

func (ks *VaultSyncKeyStore) GetCachedManifest(itemID string) (*envelope.CachedManifestEntry, error) {
	if err := ks.checkAccessible(); err != nil {
		return nil, err
	}
	ks.ramMu.Lock()
	defer ks.ramMu.Unlock()
	if e, ok := ks.manifestCache[itemID]; ok {
		cp := e
		return &cp, nil
	}
	return nil, nil
}

func (ks *VaultSyncKeyStore) PutCachedManifest(entry envelope.CachedManifestEntry) error {
	if err := ks.checkAccessible(); err != nil {
		return err
	}
	ks.ramMu.Lock()
	ks.manifestCache[entry.ItemID] = entry
	ks.ramMu.Unlock()
	return nil
}

func (ks *VaultSyncKeyStore) DeleteCachedManifest(itemID string) error {
	if err := ks.checkAccessible(); err != nil {
		return err
	}
	ks.ramMu.Lock()
	delete(ks.manifestCache, itemID)
	ks.ramMu.Unlock()
	return nil
}

func (ks *VaultSyncKeyStore) PruneCachedManifests(activeItemIDs map[string]struct{}) error {
	if err := ks.checkAccessible(); err != nil {
		return err
	}
	ks.ramMu.Lock()
	for id := range ks.manifestCache {
		if _, ok := activeItemIDs[id]; !ok {
			delete(ks.manifestCache, id)
		}
	}
	ks.ramMu.Unlock()
	return nil
}

func syncCheckpointKey(direction, msgID string, partID uint32) string {
	return direction + ":" + strings.ToLower(strings.TrimSpace(msgID)) + ":" + strconv.FormatUint(uint64(partID), 10)
}

func (ks *VaultSyncKeyStore) GetCheckpoint(direction, msgID string, partID uint32) (*envelope.TransferCheckpoint, error) {
	if err := ks.checkAccessible(); err != nil {
		return nil, err
	}
	k := syncCheckpointKey(direction, msgID, partID)
	now := time.Now().Unix()
	ks.ramMu.Lock()
	defer ks.ramMu.Unlock()
	if cp, ok := ks.checkpoints[k]; ok {
		if cp.ExpiresAt > 0 && cp.ExpiresAt < now {
			delete(ks.checkpoints, k)
			return nil, nil
		}
		out := cp
		return &out, nil
	}
	return nil, nil
}

func (ks *VaultSyncKeyStore) PutCheckpoint(cp envelope.TransferCheckpoint) error {
	if err := ks.checkAccessible(); err != nil {
		return err
	}
	cp.Key = syncCheckpointKey(cp.Direction, cp.MsgID, cp.PartID)
	ks.ramMu.Lock()
	ks.checkpoints[cp.Key] = cp
	ks.ramMu.Unlock()
	return nil
}

func (ks *VaultSyncKeyStore) DeleteCheckpoint(direction, msgID string, partID uint32) error {
	if err := ks.checkAccessible(); err != nil {
		return err
	}
	k := syncCheckpointKey(direction, msgID, partID)
	ks.ramMu.Lock()
	delete(ks.checkpoints, k)
	ks.ramMu.Unlock()
	return nil
}
