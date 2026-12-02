package main

import (
	"errors"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
)

func (e *coreEngine) dispatchSSHSFTPRPC(method, payloadJSON string) (any, bool, error) {
	switch method {
	case "listServers":
		store, _, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		list := store.ListServers()
		if list == nil {
			list = []models.ServerView{}
		}
		return list, true, nil

	case "saveServer":
		var req models.ServerSaveRequest
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		srv, err := store.SaveServer(req)
		return srv, true, err

	case "deleteServer":
		var req struct {
			ID string `json:"id"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		if err := store.DeleteServer(req.ID); err != nil {
			return nil, true, err
		}
		return true, true, nil

	case "testServerConnection":
		var req models.ServerSaveRequest
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		msg, err := sshMgr.TestConnection(e.bgContext(), req)
		return msg, true, err

	case "listSSHKeys":
		store, _, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		keys := store.ListSSHKeys()
		if keys == nil {
			keys = []models.SSHKeyMeta{}
		}
		return keys, true, nil

	case "generateSSHKey":
		var req struct {
			Name       string `json:"name"`
			Algorithm  string `json:"algorithm"`
			Passphrase string `json:"passphrase"`
			Comment    string `json:"comment"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		meta, err := store.GenerateSSHKey(req.Name, req.Algorithm, req.Passphrase, req.Comment)
		return meta, true, err

	case "importSSHKey":
		var req struct {
			Name       string `json:"name"`
			PEMContent string `json:"pemContent"`
			Passphrase string `json:"passphrase"`
			Comment    string `json:"comment"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		if len(req.PEMContent) > 256*1024 {
			return nil, true, errors.New("密钥内容体积过大")
		}
		meta, err := store.ImportSSHKey(req.Name, req.PEMContent, req.Passphrase, req.Comment)
		return meta, true, err

	case "renameSSHKey":
		var req struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		meta, err := store.RenameSSHKey(req.ID, req.Name)
		return meta, true, err

	case "deleteSSHKey":
		var req struct {
			ID string `json:"id"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		store, _, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		if err := store.DeleteSSHKey(req.ID); err != nil {
			return nil, true, err
		}
		return true, true, nil

	case "deploySSHKey":
		var req struct {
			KeyID        string   `json:"keyId"`
			ServerIDs    []string `json:"serverIds"`
			NewPort      int      `json:"newPort"`
			ClearOldKeys bool     `json:"clearOldKeys"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		res, err := sshMgr.DeploySSHKeyToServers(e.bgContext(), req.KeyID, req.ServerIDs, req.NewPort, req.ClearOldKeys)
		if res == nil {
			res = []models.KeyDeployResult{}
		}
		return res, true, err

	case "getSSHCacheInfo":
		_, sshMgr, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		return sshMgr.GetSSHCacheInfo(), true, nil

	case "clearSSHHostCache":
		var req struct {
			Host string `json:"host"`
			Port int    `json:"port"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		res, err := sshMgr.ClearSSHHostCache(req.Host, req.Port)
		return res, true, err

	case "clearAllSSHCache":
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		res, err := sshMgr.ClearAllSSHCache()
		return res, true, err

	case "connectServer":
		var req struct {
			ServerID string `json:"serverId"`
			Cols     int    `json:"cols"`
			Rows     int    `json:"rows"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		info, err := sshMgr.Connect(e.bgContext(), req.ServerID, req.Cols, req.Rows)
		return info, true, err

	case "disconnectSession":
		var req struct {
			SessionID string `json:"sessionId"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.readyDeps()
		if err != nil {
			return nil, true, err
		}
		e.cancelShortcutRun(req.SessionID)
		sshMgr.Disconnect(req.SessionID)
		return true, true, nil

	case "resizeTerminal":
		var req struct {
			SessionID string `json:"sessionId"`
			Cols      int    `json:"cols"`
			Rows      int    `json:"rows"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		if err := sshMgr.Resize(req.SessionID, req.Cols, req.Rows); err != nil {
			return nil, true, err
		}
		return true, true, nil

	case "setSessionCWD":
		var req struct {
			SessionID  string `json:"sessionId"`
			RemotePath string `json:"remotePath"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		sshMgr.SetSessionCWD(req.SessionID, req.RemotePath)
		return true, true, nil

	case "getSessionMetrics":
		var req struct {
			SessionID string `json:"sessionId"`
		}
		if err := decodePayload(payloadJSON, &req); err != nil {
			return nil, true, err
		}
		_, sshMgr, err := e.unlockedDeps()
		if err != nil {
			return nil, true, err
		}
		metrics, err := sshMgr.GetSessionMetrics(req.SessionID)
		return metrics, true, err

	default:
		return e.dispatchSFTPRPC(method, payloadJSON)
	}
}
