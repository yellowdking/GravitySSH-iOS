package main

import (
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshclient"
	"github.com/yellowdking/GravitySSH-iOS/internal/updater"
	"github.com/yellowdking/GravitySSH-iOS/internal/vault"
)

func (e *coreEngine) dispatchVaultRPC(method, payloadJSON string) (any, bool, error) {
	switch method {
	case "getVaultLockState":
		store, _, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		return store.LockState(), true, nil

	case "unlockVault":
		var req struct {
			Password string `json:"password"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		if err := store.Unlock(req.Password); err != nil {
			return nil, true, err
		}
		return true, true, nil

	case "lockVault":
		if err := e.lockVaultInternal(); err != nil {
			return nil, true, err
		}
		return true, true, nil

	case "setVaultPassword":
		var req struct {
			CurrentPassword string `json:"currentPassword"`
			NewPassword     string `json:"newPassword"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		if err := store.SetPassword(req.CurrentPassword, req.NewPassword); err != nil {
			return nil, true, err
		}
		return true, true, nil

	case "resetVaultWithBackup":
		backupPath, err := e.resetVaultWithBackup()
		if err != nil {
			return nil, true, err
		}
		return backupPath, true, nil

	case "getSettings":
		store, _, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		return store.GetSettings(), true, nil

	case "saveSettings":
		var settings models.AppSettings
		if err := decodePayload(payloadJSON, &settings); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		saved, err := store.SaveSettings(settings)
		return saved, true, err

	case "checkForUpdates":
		if _, _, err := e.readyDeps(); err != nil {
			return nil, true, err
		}
		res, err := updater.CheckLatestRelease(e.bgContext(), e.getAppVersion())
		return res, true, err

	default:
		return nil, false, nil
	}
}

func (e *coreEngine) lockVaultInternal() error {
	store, sshMgr, err := e.readyDeps()
	if err != nil {
		return err
	}
	e.cancelAllShortcutRuns()
	e.cancelAllSyncOnLock()
	if sshMgr != nil {
		sshMgr.CloseAll()
	}
	if store.LockState().HasPassword {
		if err := store.Lock(); err != nil {
			return err
		}
	} else {
		if err := store.LockBiometric(); err != nil {
			return err
		}
	}
	e.events.pushEnvelope(CoreEventEnvelope{Type: "vault:locked"})
	return nil
}

func (e *coreEngine) resetVaultWithBackup() (string, error) {
	if _, _, err := e.readyDeps(); err != nil {
		return "", err
	}

	e.cancelAllShortcutRuns()
	e.cancelAllSyncOnLock()

	e.mu.Lock()
	oldSSH := e.sshMgr
	oldStore := e.store
	dataDir := e.dataDir
	khPath := e.knownHostsPath
	protector := e.protector
	e.mu.Unlock()

	if oldSSH != nil {
		oldSSH.CloseAll()
	}
	if oldStore != nil {
		_ = oldStore.Close()
	}

	vaultPath := filepath.Join(dataDir, "gsshconfig", "vault.gsv")
	backupPath := fmt.Sprintf("%s.bak.%d", vaultPath, time.Now().Unix())
	for {
		if _, statErr := os.Stat(backupPath); os.IsNotExist(statErr) {
			break
		}
		backupPath = fmt.Sprintf("%s.bak.%d", vaultPath, time.Now().UnixNano())
	}

	if raw, readErr := os.ReadFile(vaultPath); readErr == nil {
		if writeErr := os.WriteFile(backupPath, raw, 0o600); writeErr != nil {
			return "", fmt.Errorf("备份保险库失败: %w", writeErr)
		}
		_ = os.Remove(vaultPath)
	} else if !os.IsNotExist(readErr) {
		return "", fmt.Errorf("读取旧保险库失败: %w", readErr)
	}
	_ = os.Remove(vaultPath + ".bak")

	newStore, err := vault.Open(vaultPath, protector)
	if err != nil {
		return "", fmt.Errorf("重建保险库失败: %w", err)
	}
	newSSH := sshclient.NewManager(newStore, e)
	newSSH.SetKnownHostsPath(khPath)

	e.mu.Lock()
	e.store = newStore
	e.sshMgr = newSSH
	e.mu.Unlock()

	return backupPath, nil
}
