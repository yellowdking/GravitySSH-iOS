package syncsvc

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/vault"
	"github.com/yellowdking/synctool/sdk/go/client"
	synccrypto "github.com/yellowdking/synctool/sdk/go/crypto"
	"github.com/yellowdking/synctool/sdk/go/envelope"
)

const (
	defaultControlTimeout = 20 * time.Second
	defaultOfferWaitMax   = 20 * time.Second
	defaultFlowTTLSec     = 300
	maxTrackedFlows       = 24
	syncPlatformIOS       = "ios"
)

type relayCertHealth struct {
	expiresAt         int64
	rotateRecommended bool
}

// EventEmitter forwards real-time sync state/inbox events to the host runtime.
type EventEmitter func(eventName string, payload any)

// PreviewStager stages decrypted SyncBundles into the app's bounded TTL RAM preview cache.
type PreviewStager func(bundle models.SyncBundle) models.SyncReceivePreview

// Manager coordinates synctool-v1 Client instances, two-phase Inbox watching,
// interactive Mode A pairing/oneshot/direct flows, and instant teardown on LockVault/shutdown.
type Manager struct {
	mu             sync.Mutex
	emit           EventEmitter
	stageFn        PreviewStager
	clearPreviewFn func(previewID string)

	labelMu      sync.RWMutex
	defaultLabel string

	activeStore     *vault.Store
	activeClient    *client.Client
	activeRelayKey  string
	activeTempDir   string
	retiredClients  []*client.Client
	retiredTempDirs []string

	certMu     sync.RWMutex
	certHealth map[string]relayCertHealth

	watchMu        sync.Mutex
	watchDesired   bool
	watchPaused    bool
	watchCancel    context.CancelFunc
	watchStore     *vault.Store
	watchParentCtx context.Context
	watchSeq       uint64

	flowMu sync.Mutex
	flows  map[string]*flowSession
}

// NewManager creates a new Sync Session Manager.
func NewManager(emit EventEmitter, stageFn PreviewStager) *Manager {
	return &Manager{
		emit:         emit,
		stageFn:      stageFn,
		defaultLabel: "iPhone",
		certHealth:   make(map[string]relayCertHealth),
		flows:        make(map[string]*flowSession),
	}
}

// SetPreviewClearer registers an optional callback used to purge a single staged preview on error/cancel.
func (m *Manager) SetPreviewClearer(fn func(previewID string)) {
	if m == nil {
		return
	}
	m.mu.Lock()
	m.clearPreviewFn = fn
	m.mu.Unlock()
}

func (m *Manager) clearPreview(previewID string) {
	if m == nil || strings.TrimSpace(previewID) == "" {
		return
	}
	m.mu.Lock()
	fn := m.clearPreviewFn
	m.mu.Unlock()
	if fn != nil {
		fn(previewID)
	}
}

// SetDefaultDeviceLabel overrides the default fallback device name (e.g. UIDevice.current.name from GravityCoreInit).
func (m *Manager) SetDefaultDeviceLabel(name string) {
	if m == nil {
		return
	}
	trimmed := truncateRunes(name, 64)
	if trimmed == "" {
		trimmed = "iPhone"
	}
	m.labelMu.Lock()
	m.defaultLabel = trimmed
	m.labelMu.Unlock()
}

func (m *Manager) fallbackDeviceLabel() string {
	if m != nil {
		m.labelMu.RLock()
		lbl := m.defaultLabel
		m.labelMu.RUnlock()
		if strings.TrimSpace(lbl) != "" {
			return lbl
		}
	}
	return "iPhone"
}

func (m *Manager) effectiveLocalLabel(ks *vault.VaultSyncKeyStore) (string, error) {
	lbl, err := ks.GetLocalLabel()
	if err != nil {
		return "", err
	}
	if strings.TrimSpace(lbl) != "" {
		return truncateRunes(lbl, 64), nil
	}
	return m.fallbackDeviceLabel(), nil
}

func relayCacheKey(prof *envelope.RelayProfile, label string) string {
	if prof == nil {
		return ""
	}
	pins, _ := envelope.NormalizeSPKIPins(prof.SPKIPins, prof.SPKISHA256, prof.SPKIPin)
	return prof.Endpoint + "|" + prof.TLSMode + "|" + strings.Join(pins, ",") + "|" + prof.AccessKey + "|" + label
}

func (m *Manager) recordCertHealth(relayID string, expiresAt int64, rotate bool) {
	if relayID == "" || expiresAt <= 0 {
		return
	}
	m.certMu.Lock()
	m.certHealth[relayID] = relayCertHealth{
		expiresAt:         expiresAt,
		rotateRecommended: rotate,
	}
	m.certMu.Unlock()
}

func (m *Manager) getCertHealth(relayID string) relayCertHealth {
	m.certMu.RLock()
	defer m.certMu.RUnlock()
	return m.certHealth[relayID]
}

func (m *Manager) emitEvent(name string, payload any) {
	if m != nil && m.emit != nil {
		m.emit(name, payload)
	}
}

func (m *Manager) newSDKClient(store *vault.Store, prof *envelope.RelayProfile) (*client.Client, string, error) {
	ks := store.SyncKeyStore()
	label, err := m.effectiveLocalLabel(ks)
	if err != nil {
		return nil, "", err
	}
	tmpDir := filepath.Join(os.TempDir(), "gssh-synctool-"+uuid.NewString())
	if err := os.MkdirAll(tmpDir, 0o700); err != nil {
		return nil, "", envelope.WrapError(envelope.ErrCodeStorageIO, false, 0, "create synctool temp dir", err)
	}
	cli, err := client.New(client.Config{
		AppID:       AppID,
		DeviceLabel: label,
		Platform:    syncPlatformIOS,
		Relay:       prof,
		KeyStore:    ks,
		TempDir:     tmpDir,
		OnCertExpiring: func(ev envelope.RelayCertExpiringEvent) {
			m.recordCertHealth(ev.RelayID, ev.ExpiresAt, true)
		},
	})
	if err != nil {
		_ = os.RemoveAll(tmpDir)
		return nil, "", err
	}
	return cli, tmpDir, nil
}

func (m *Manager) getOrCreateClient(store *vault.Store) (*client.Client, *envelope.RelayProfile, string, error) {
	if store == nil || store.IsLocked() {
		return nil, nil, "", errors.New("保险库已锁定，请先解锁")
	}
	ks := store.SyncKeyStore()
	prof, mode, err := ResolveActiveRelay(ks)
	if err != nil {
		return nil, nil, "", err
	}
	if mode == "disabled" || prof == nil {
		m.resetActiveClient()
		return nil, nil, "disabled", errRelayDisabled
	}
	label, err := m.effectiveLocalLabel(ks)
	if err != nil {
		return nil, nil, "", err
	}
	key := relayCacheKey(prof, label)

	m.mu.Lock()
	if m.activeClient != nil && m.activeStore == store && m.activeRelayKey == key {
		cli := m.activeClient
		m.mu.Unlock()
		return cli, prof, mode, nil
	}
	oldCli := m.activeClient
	oldTmp := m.activeTempDir
	m.activeClient = nil
	m.activeStore = nil
	m.activeRelayKey = ""
	m.activeTempDir = ""
	m.mu.Unlock()

	if oldCli != nil {
		oldCli.Close()
	}
	if oldTmp != "" {
		_ = os.RemoveAll(oldTmp)
	}

	cli, tmpDir, err := m.newSDKClient(store, prof)
	if err != nil {
		return nil, nil, "", err
	}

	m.mu.Lock()
	if m.activeClient != nil && m.activeStore == store && m.activeRelayKey == key {
		keep := m.activeClient
		m.mu.Unlock()
		cli.Close()
		_ = os.RemoveAll(tmpDir)
		return keep, prof, mode, nil
	}
	displacedCli := m.activeClient
	displacedTmp := m.activeTempDir
	m.activeStore = store
	m.activeClient = cli
	m.activeRelayKey = key
	m.activeTempDir = tmpDir
	m.mu.Unlock()

	if displacedCli != nil {
		displacedCli.Close()
	}
	if displacedTmp != "" {
		_ = os.RemoveAll(displacedTmp)
	}
	return cli, prof, mode, nil
}

func (m *Manager) resetActiveClient() {
	m.mu.Lock()
	oldCli := m.activeClient
	oldTmp := m.activeTempDir
	retiredClis := m.retiredClients
	retiredTmps := m.retiredTempDirs
	m.activeClient = nil
	m.activeStore = nil
	m.activeRelayKey = ""
	m.activeTempDir = ""
	m.retiredClients = nil
	m.retiredTempDirs = nil
	m.mu.Unlock()

	if oldCli != nil {
		oldCli.Close()
	}
	for _, rc := range retiredClis {
		if rc != nil {
			rc.Close()
		}
	}
	if oldTmp != "" {
		_ = os.RemoveAll(oldTmp)
	}
	for _, rt := range retiredTmps {
		if rt != "" {
			_ = os.RemoveAll(rt)
		}
	}
}

func (m *Manager) retireClientForLabelChange() {
	m.mu.Lock()
	if m.activeClient != nil {
		m.retiredClients = append(m.retiredClients, m.activeClient)
		m.activeClient = nil
	}
	if m.activeTempDir != "" {
		m.retiredTempDirs = append(m.retiredTempDirs, m.activeTempDir)
		m.activeTempDir = ""
	}
	m.activeStore = nil
	m.activeRelayKey = ""
	m.mu.Unlock()
}

// CloseAllOnLock cancels all active interactive flows and WatchInbox SSE streams,
// closes the active synctool Client, and clears RAM caches on VaultSyncKeyStore.
func (m *Manager) CloseAllOnLock() {
	if m == nil {
		return
	}
	m.StopWatchInbox()
	m.cancelAllFlows("保险库已锁定，同步已中断")

	m.mu.Lock()
	st := m.activeStore
	m.mu.Unlock()

	m.resetActiveClient()
	if st != nil {
		st.SyncKeyStore().ClearRAMCaches()
	}
}

func toSyncPairedDevice(c envelope.DeviceCard) models.SyncPairedDevice {
	return models.SyncPairedDevice{
		DeviceID: c.DeviceID,
		Label:    c.Label,
		Platform: c.Platform,
		RelayID:  c.RelayID,
		IssuedAt: c.IssuedAt,
		PairedAt: c.PairedAt,
	}
}

// GetRelayStatus returns the secret-redacted active SyncRelayStatus without performing any network calls.
func (m *Manager) GetRelayStatus(store *vault.Store) (models.SyncRelayStatus, error) {
	if store == nil || store.IsLocked() {
		return models.SyncRelayStatus{}, errors.New("保险库已锁定，请先解锁")
	}
	ks := store.SyncKeyStore()
	prof, mode, err := ResolveActiveRelay(ks)
	if err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	unlocked, err := ks.IsOfficialRelayUnlocked()
	if err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	if mode == "disabled" || prof == nil {
		return models.SyncRelayStatus{
			Mode:             "disabled",
			OfficialUnlocked: false,
		}, nil
	}
	ch := m.getCertHealth(prof.RelayID)
	return BuildRelayStatus(prof, mode, unlocked, ch.expiresAt, ch.rotateRecommended), nil
}

// GetOverview returns local device ID/label, active relay status (secret-redacted), and paired devices.
func (m *Manager) GetOverview(store *vault.Store) (models.SyncOverview, error) {
	relayStatus, err := m.GetRelayStatus(store)
	if err != nil {
		return models.SyncOverview{}, err
	}
	ks := store.SyncKeyStore()
	seed, err := ks.LoadOrCreateMasterSeed()
	if err != nil {
		return models.SyncOverview{}, FormatSyncError(err)
	}
	dk, err := synccrypto.DeriveDeviceKeys(seed[:])
	clear(seed[:])
	if err != nil {
		return models.SyncOverview{}, FormatSyncError(err)
	}
	deviceID := dk.DeviceID
	dk.Zero()

	label, err := m.effectiveLocalLabel(ks)
	if err != nil {
		return models.SyncOverview{}, FormatSyncError(err)
	}
	cards, err := ks.ListDevices()
	if err != nil {
		return models.SyncOverview{}, FormatSyncError(err)
	}
	devices := make([]models.SyncPairedDevice, 0, len(cards))
	for _, c := range cards {
		devices = append(devices, toSyncPairedDevice(c))
	}
	return models.SyncOverview{
		LocalDeviceID:    deviceID,
		LocalDeviceLabel: label,
		Relay:            relayStatus,
		PairedDevices:    devices,
	}, nil
}

func (m *Manager) hasActiveFlow() bool {
	m.flowMu.Lock()
	defer m.flowMu.Unlock()
	for _, s := range m.flows {
		if !isTerminalFlowState(s.snapshot().State) {
			return true
		}
	}
	return false
}

func normalizeSyncInput(raw string) string {
	trimmed := strings.TrimSpace(raw)
	const prefix = "synctool://"
	if len(trimmed) >= len(prefix) && strings.EqualFold(trimmed[:len(prefix)], prefix) {
		var b strings.Builder
		b.Grow(len(trimmed))
		for i := 0; i < len(trimmed); i++ {
			switch trimmed[i] {
			case ' ', '\t', '\r', '\n':
				continue
			default:
				b.WriteByte(trimmed[i])
			}
		}
		return b.String()
	}
	return trimmed
}

// SetCustomRelay validates and persists a custom synctool://relay URI (or clears it when rawURI == "").
func (m *Manager) SetCustomRelay(store *vault.Store, rawURI string) (models.SyncRelayStatus, error) {
	if store == nil || store.IsLocked() {
		return models.SyncRelayStatus{}, errors.New("保险库已锁定，请先解锁")
	}
	ks := store.SyncKeyStore()
	trimmed := normalizeSyncInput(rawURI)
	if trimmed == "" {
		if err := ks.SetCustomRelay(nil); err != nil {
			return models.SyncRelayStatus{}, FormatSyncError(err)
		}
		unlocked, err := ks.IsOfficialRelayUnlocked()
		if err != nil {
			return models.SyncRelayStatus{}, FormatSyncError(err)
		}
		wasDesired, parentCtx := m.pauseWatchForRestart(store)
		m.cancelAllFlows("已切换同步中继，操作已取消")
		m.resetActiveClient()
		if !unlocked {
			return models.SyncRelayStatus{
				Mode:             "disabled",
				OfficialUnlocked: false,
			}, nil
		}
		def, err := BuiltInRelayProfile()
		if err != nil {
			return models.SyncRelayStatus{}, FormatSyncError(err)
		}
		if wasDesired && parentCtx != nil && parentCtx.Err() == nil && !store.IsLocked() {
			_ = m.StartWatchInbox(parentCtx, store)
		}
		ch := m.getCertHealth(def.RelayID)
		return BuildRelayStatus(def, "default", true, ch.expiresAt, ch.rotateRecommended), nil
	}

	prof, err := envelope.ParseRelayURI(trimmed)
	if err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	if err := ks.SetCustomRelay(prof); err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	unlocked, _ := ks.IsOfficialRelayUnlocked()
	wasDesired, parentCtx := m.pauseWatchForRestart(store)
	m.cancelAllFlows("已切换同步中继，操作已取消")
	m.resetActiveClient()
	if wasDesired && parentCtx != nil && parentCtx.Err() == nil && !store.IsLocked() {
		_ = m.StartWatchInbox(parentCtx, store)
	}
	ch := m.getCertHealth(prof.RelayID)
	return BuildRelayStatus(prof, "custom", unlocked, ch.expiresAt, ch.rotateRecommended), nil
}

// UnlockOfficialRelay verifies the unlock code in constant time against SHA-256, persists OfficialRelayUnlocked=true,
// clears any custom relay so official relay activates immediately, and restarts WatchInbox if desired.
func (m *Manager) UnlockOfficialRelay(store *vault.Store, code string) (models.SyncRelayStatus, error) {
	if store == nil || store.IsLocked() {
		return models.SyncRelayStatus{}, errors.New("保险库已锁定，请先解锁")
	}
	if !verifyOfficialRelayUnlockCode(code) {
		return models.SyncRelayStatus{}, errInvalidUnlockCode
	}
	ks := store.SyncKeyStore()
	if err := ks.SetOfficialRelayUnlocked(true); err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	if err := ks.SetCustomRelay(nil); err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	wasDesired, parentCtx := m.pauseWatchForRestart(store)
	m.cancelAllFlows("已切换同步中继，操作已取消")
	m.resetActiveClient()
	def, err := BuiltInRelayProfile()
	if err != nil {
		return models.SyncRelayStatus{}, FormatSyncError(err)
	}
	if wasDesired && parentCtx != nil && parentCtx.Err() == nil && !store.IsLocked() {
		_ = m.StartWatchInbox(parentCtx, store)
	}
	ch := m.getCertHealth(def.RelayID)
	return BuildRelayStatus(def, "default", true, ch.expiresAt, ch.rotateRecommended), nil
}

// TestRelay probes connectivity, capabilities, RTT, clock skew, and TLS cert expiration on rawURI (or active relay if empty).
func (m *Manager) TestRelay(ctx context.Context, store *vault.Store, rawURI string) (models.SyncPingInfo, error) {
	var (
		prof *envelope.RelayProfile
		err  error
	)
	if trimmed := normalizeSyncInput(rawURI); trimmed != "" {
		prof, err = envelope.ParseRelayURI(trimmed)
		if err != nil {
			return models.SyncPingInfo{}, FormatSyncError(err)
		}
	} else {
		if store == nil || store.IsLocked() {
			return models.SyncPingInfo{}, errors.New("保险库已锁定，请先解锁")
		}
		var mode string
		prof, mode, err = ResolveActiveRelay(store.SyncKeyStore())
		if err != nil {
			return models.SyncPingInfo{}, FormatSyncError(err)
		}
		if mode == "disabled" || prof == nil {
			return models.SyncPingInfo{}, errRelayDisabled
		}
	}

	tmpCli, err := client.New(client.Config{
		AppID:    AppID,
		Platform: syncPlatformIOS,
		Relay:    prof,
		KeyStore: envelope.NewMemoryKeyStore(),
	})
	if err != nil {
		return models.SyncPingInfo{}, FormatSyncError(err)
	}
	defer tmpCli.Close()

	pingCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()

	pingRes, err := tmpCli.Ping(pingCtx)
	if err != nil {
		return models.SyncPingInfo{}, FormatSyncError(err)
	}
	spoolMode := pingRes.SpoolBackend
	if caps, cErr := tmpCli.Capabilities(pingCtx); cErr == nil && caps != nil {
		if spoolMode == "" {
			spoolMode = caps.Spool.Backend
		}
		if !caps.Spool.Enabled && spoolMode == "" {
			spoolMode = "off"
		}
	}
	if spoolMode == "" {
		spoolMode = "off"
	}
	m.recordCertHealth(prof.RelayID, pingRes.CertExpiresAt, pingRes.CertRotateRecommended)

	return models.SyncPingInfo{
		RTTMs:                 pingRes.RTTMs,
		Profile:               pingRes.Profile,
		SpoolMode:             spoolMode,
		ClockOffsetSec:        pingRes.ClockOffsetSec,
		CertExpiresAt:         formatUnixRFC3339(pingRes.CertExpiresAt),
		CertRotateRecommended: pingRes.CertRotateRecommended,
	}, nil
}

// SetDeviceLabel updates the local device's human-readable label (1..64 UTF-8 chars, or "" to reset to fallback).
func (m *Manager) SetDeviceLabel(store *vault.Store, label string) error {
	trimmed := strings.TrimSpace(label)
	if trimmed != "" && utf8.RuneCountInString(trimmed) > 64 {
		return errors.New("设备名称长度不能超过 64 个字符")
	}
	if err := store.SyncKeyStore().SetLocalLabel(trimmed); err != nil {
		return FormatSyncError(err)
	}
	wasDesired, parentCtx := m.pauseWatchForRestart(store)
	if !m.hasActiveFlow() {
		m.resetActiveClient()
	} else {
		m.retireClientForLabelChange()
	}
	if wasDesired && parentCtx != nil && parentCtx.Err() == nil && !store.IsLocked() {
		_ = m.StartWatchInbox(parentCtx, store)
	}
	return nil
}
