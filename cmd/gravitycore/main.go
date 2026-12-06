package main

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/yellowdking/GravitySSH-iOS/internal/crypto"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshclient"
	"github.com/yellowdking/GravitySSH-iOS/internal/syncsvc"
	"github.com/yellowdking/GravitySSH-iOS/internal/vault"
)

const (
	iosMemoryLimitBytes = 256 << 20 // 256 MiB
	defaultAppVersion   = "2.0.4"
)

var (
	globalEngine = newCoreEngine()
	closedBgCtx  = func() context.Context {
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		return ctx
	}()
)

type rpcResponse struct {
	OK    bool   `json:"ok"`
	Data  any    `json:"data,omitempty"`
	Error string `json:"error,omitempty"`
}

func okJSON(data any) string {
	raw, err := json.Marshal(rpcResponse{OK: true, Data: data})
	if err != nil {
		return errJSON(err)
	}
	return string(raw)
}

func errJSON(err error) string {
	msg := "未知错误"
	if err != nil && strings.TrimSpace(err.Error()) != "" {
		msg = err.Error()
	}
	raw, _ := json.Marshal(rpcResponse{OK: false, Error: msg})
	return string(raw)
}

func decodePayload(payloadJSON string, dst any) error {
	trimmed := strings.TrimSpace(payloadJSON)
	if trimmed == "" || trimmed == "{}" || trimmed == "null" {
		return nil
	}
	return json.Unmarshal([]byte(trimmed), dst)
}

type coreEngine struct {
	lifecycleMu     sync.Mutex
	mu              sync.RWMutex
	initialized     bool
	dataDir         string
	tempDir         string
	prevTmpDir      string
	hadPrevTmpDir   bool
	overrodeTmpDir  bool
	deviceName      string
	appVersion      string
	knownHostsPath  string
	protector       crypto.KeyProtector
	store           *vault.Store
	sshMgr          *sshclient.Manager
	syncMgr         *syncsvc.Manager
	syncCache       *syncPreviewCache
	events            *eventQueue
	inboxMu           sync.Mutex
	inboxFetchRunning bool
	inboxFetchDirty   bool
	inboxWg           sync.WaitGroup
	inboxEpoch        atomic.Uint64
	bgCtx             context.Context
	bgCancel          context.CancelFunc
	shortcutMu      sync.Mutex
	shortcutRunners map[string]*sessionShortcutRunner
}

func newCoreEngine() *coreEngine {
	e := &coreEngine{
		events:          newEventQueue(),
		syncCache:       newSyncPreviewCache(),
		shortcutRunners: make(map[string]*sessionShortcutRunner),
	}
	e.syncMgr = syncsvc.NewManager(e.handleSyncEvent, e.buildSyncPreview)
	e.syncMgr.SetPreviewClearer(e.clearStagedSyncPreview)
	return e
}

func parseKeyHex32(rawHex string) ([]byte, error) {
	clean := strings.TrimSpace(rawHex)
	if len(clean) != 64 {
		return nil, errors.New("deviceKeyHex 必须为 64 位十六进制密钥")
	}
	key, err := hex.DecodeString(clean)
	if err != nil || len(key) != 32 {
		return nil, errors.New("deviceKeyHex 十六进制格式无效")
	}
	return key, nil
}

func (e *coreEngine) Init(dataDir, tempDir, deviceName, appVersion, deviceKeyHex string) string {
	debug.SetMemoryLimit(iosMemoryLimitBytes)

	cleanDataDir := strings.TrimSpace(dataDir)
	if cleanDataDir == "" {
		return errJSON(errors.New("dataDir 不能为空"))
	}
	rawKey, err := parseKeyHex32(deviceKeyHex)
	if err != nil {
		return errJSON(err)
	}
	protector, err := crypto.NewRawKeyProtector(rawKey)
	clear(rawKey)
	if err != nil {
		return errJSON(err)
	}

	e.lifecycleMu.Lock()
	defer e.lifecycleMu.Unlock()

	// Cleanly tear down any previous engine instance (and restore previous TMPDIR) before re-initializing.
	e.teardownExistingLocked()

	cleanTemp := strings.TrimSpace(tempDir)
	var prevTmp string
	var hadPrevTmp, setTmp bool
	if cleanTemp != "" {
		if mkErr := os.MkdirAll(cleanTemp, 0o700); mkErr == nil {
			prevTmp, hadPrevTmp = os.LookupEnv("TMPDIR")
			_ = os.Setenv("TMPDIR", cleanTemp)
			setTmp = true
		}
	}

	khPath := filepath.Join(cleanDataDir, "ssh", "known_hosts")
	if err := os.MkdirAll(filepath.Dir(khPath), 0o700); err != nil {
		if setTmp {
			restoreTmpDirEnv(prevTmp, hadPrevTmp)
		}
		return errJSON(fmt.Errorf("初始化主机指纹目录失败: %w", err))
	}
	sshclient.SetKnownHostsPath(khPath)

	vaultPath := filepath.Join(cleanDataDir, "gsshconfig", "vault.gsv")

	store, err := vault.Open(vaultPath, protector)
	if err != nil {
		if setTmp {
			restoreTmpDirEnv(prevTmp, hadPrevTmp)
		}
		return errJSON(fmt.Errorf("初始化保险库失败: %w", err))
	}

	sshMgr := sshclient.NewManager(store, e)
	sshMgr.SetKnownHostsPath(khPath)

	devName := strings.TrimSpace(deviceName)
	if devName == "" {
		devName = "iPhone"
	}
	ver := strings.TrimSpace(appVersion)
	if ver == "" {
		ver = defaultAppVersion
	}

	bgCtx, bgCancel := context.WithCancel(context.Background())

	e.mu.Lock()
	e.initialized = true
	e.dataDir = cleanDataDir
	e.tempDir = cleanTemp
	e.prevTmpDir = prevTmp
	e.hadPrevTmpDir = hadPrevTmp
	e.overrodeTmpDir = setTmp
	e.deviceName = devName
	e.appVersion = ver
	e.knownHostsPath = khPath
	e.protector = protector
	e.store = store
	e.sshMgr = sshMgr
	e.bgCtx = bgCtx
	e.bgCancel = bgCancel
	if e.syncCache == nil {
		e.syncCache = newSyncPreviewCache()
	}
	e.mu.Unlock()

	e.syncMgr.SetDefaultDeviceLabel(devName)
	return okJSON(store.LockState())
}

func restoreTmpDirEnv(prev string, hadPrev bool) {
	if hadPrev {
		_ = os.Setenv("TMPDIR", prev)
	} else {
		_ = os.Unsetenv("TMPDIR")
	}
}

func (e *coreEngine) teardownExisting() {
	e.lifecycleMu.Lock()
	defer e.lifecycleMu.Unlock()
	e.teardownExistingLocked()
}

func (e *coreEngine) teardownExistingLocked() {
	e.cancelAllShortcutRuns()
	e.bumpInboxEpochAndStopRefresh()
	if e.syncMgr != nil {
		e.syncMgr.CloseAllOnLock()
	}

	e.mu.Lock()
	oldCancel := e.bgCancel
	oldSSH := e.sshMgr
	oldStore := e.store
	oldCache := e.syncCache
	oldPrevTmp := e.prevTmpDir
	oldHadPrevTmp := e.hadPrevTmpDir
	oldOverrodeTmp := e.overrodeTmpDir
	e.bgCancel = nil
	e.bgCtx = nil
	e.sshMgr = nil
	e.store = nil
	e.overrodeTmpDir = false
	e.prevTmpDir = ""
	e.hadPrevTmpDir = false
	e.syncCache = newSyncPreviewCache()
	e.initialized = false
	e.mu.Unlock()

	if oldOverrodeTmp {
		restoreTmpDirEnv(oldPrevTmp, oldHadPrevTmp)
	}

	if oldCancel != nil {
		oldCancel()
	}
	e.inboxWg.Wait()
	if oldSSH != nil {
		oldSSH.CloseAll()
	}
	if oldCache != nil {
		oldCache.close()
	}
	if oldStore != nil {
		_ = oldStore.Close()
	}
	e.events.clear()
}

func (e *coreEngine) bgContext() context.Context {
	e.mu.RLock()
	init := e.initialized
	ctx := e.bgCtx
	e.mu.RUnlock()
	if init && ctx != nil {
		return ctx
	}
	return closedBgCtx
}

func (e *coreEngine) getAppVersion() string {
	e.mu.RLock()
	defer e.mu.RUnlock()
	if e.appVersion != "" {
		return e.appVersion
	}
	return defaultAppVersion
}

func (e *coreEngine) readyDeps() (*vault.Store, *sshclient.Manager, error) {
	e.mu.RLock()
	init := e.initialized
	store := e.store
	sshMgr := e.sshMgr
	e.mu.RUnlock()
	if !init || store == nil || sshMgr == nil {
		return nil, nil, errors.New("核心尚未初始化")
	}
	return store, sshMgr, nil
}

func (e *coreEngine) unlockedDeps() (*vault.Store, *sshclient.Manager, error) {
	store, sshMgr, err := e.readyDeps()
	if err != nil {
		return nil, nil, err
	}
	if store.IsLocked() {
		return nil, nil, errors.New("保险库已锁定，请先解锁")
	}
	return store, sshMgr, nil
}

func (e *coreEngine) unlockedStore() (*vault.Store, error) {
	store, _, err := e.unlockedDeps()
	return store, err
}

func (e *coreEngine) WriteInput(sessionID string, data []byte) int {
	_, sshMgr, err := e.unlockedDeps()
	if err != nil {
		return -1
	}
	if len(data) == 0 {
		return 0
	}
	if err := sshMgr.WriteInputBytes(sessionID, data); err != nil {
		return -1
	}
	return 0
}

func (e *coreEngine) WaitEvents(timeoutMs, maxBatch int) string {
	return e.events.waitJSON(timeoutMs, maxBatch)
}

func (e *coreEngine) SetSuspended(suspended bool) {
	e.mu.RLock()
	store := e.store
	sshMgr := e.sshMgr
	syncMgr := e.syncMgr
	e.mu.RUnlock()
	if sshMgr != nil {
		sshMgr.SetSuspended(suspended)
	}
	if syncMgr != nil {
		if suspended {
			syncMgr.PauseWatchInbox()
		} else {
			syncMgr.ResumeWatchInbox()
		}
	}
	if suspended && store != nil && !store.IsLocked() {
		_ = store.Flush()
	}
}

func (e *coreEngine) CallJSON(method, payloadJSON string) (out string) {
	defer func() {
		if r := recover(); r != nil {
			out = errJSON(fmt.Errorf("内部异常: %v", r))
		}
	}()

	data, handled, err := e.dispatchVaultRPC(method, payloadJSON)
	if !handled {
		data, handled, err = e.dispatchSSHSFTPRPC(method, payloadJSON)
	}
	if !handled {
		data, handled, err = e.dispatchCommandsRPC(method, payloadJSON)
	}
	if !handled {
		data, handled, err = e.dispatchSyncRPC(method, payloadJSON)
	}
	if !handled {
		return errJSON(fmt.Errorf("未知方法: %s", method))
	}
	if err != nil {
		return errJSON(err)
	}
	return okJSON(data)
}

func main() {}
