package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"

	"github.com/yellowdking/GravitySSH/core/models"
	"github.com/yellowdking/GravitySSH/core/updater"
)

const testVersion = "2.5.4"

func call[T any](t *testing.T, method, payload string) T {
	t.Helper()
	raw := globalEngine.CallJSON(method, payload)
	var env struct {
		OK    bool            `json:"ok"`
		Data  json.RawMessage `json:"data"`
		Error string          `json:"error"`
	}
	if err := json.Unmarshal([]byte(raw), &env); err != nil {
		t.Fatalf("%s invalid json %q: %v", method, raw, err)
	}
	if !env.OK {
		t.Fatalf("%s failed: %s", method, env.Error)
	}
	var out T
	if err := json.Unmarshal(env.Data, &out); err != nil {
		t.Fatalf("%s decode %s: %v", method, env.Data, err)
	}
	return out
}

func TestIOSGlobalEngineIntegration(t *testing.T) {
	root := t.TempDir()
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(globalEngine.Shutdown)

	raw := globalEngine.InitSimple(filepath.Join(root, "data"), filepath.Join(root, "tmp"),
		"Test-iPhone", testVersion, hex.EncodeToString(buf), "yellowdking/GravitySSH-iOS")
	var initResp struct {
		OK    bool   `json:"ok"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal([]byte(raw), &initResp); err != nil || !initResp.OK {
		t.Fatalf("init failed: %s (%v)", raw, err)
	}

	st := call[models.VaultLockState](t, "getVaultLockState", `{}`)
	if st.Locked {
		t.Fatalf("fresh vault should be unlocked: %+v", st)
	}

	srv := call[models.ServerView](t, "saveServer", `{"name":"Edge","group":"HK","host":"127.0.0.1","port":1,"username":"ubuntu","authType":"password","password":"pw","tmuxAutoAttach":true,"tmuxSessionName":"ops_1"}`)
	if srv.ID == "" || !srv.HasPassword || !srv.TmuxAutoAttach || srv.TmuxSessionName != "ops_1" {
		t.Fatalf("bad server: %+v", srv)
	}

	// v2.2.1 RPC smoke checks: tunnels (including random listenPort=0), latency probe, sync overview counts, sftpCancelTransfer, vault snapshots
	initialTunnels := call[[]models.TunnelView](t, "listTunnels", `{}`)
	if len(initialTunnels) != 0 {
		t.Fatalf("expected 0 tunnels initially, got %d", len(initialTunnels))
	}
	savedTunnel := call[models.TunnelView](t, "saveTunnel", `{"serverId":"`+srv.ID+`","name":"LocalDB","mode":"local","bindHost":"127.0.0.1","listenPort":0,"targetHost":"127.0.0.1","targetPort":5432,"autoStart":true}`)
	if savedTunnel.ID == "" || savedTunnel.Mode != "local" || savedTunnel.ListenPort != 0 || !savedTunnel.AutoStart {
		t.Fatalf("bad saved tunnel: %+v", savedTunnel)
	}
	tunnels := call[[]models.TunnelView](t, "listTunnels", `{}`)
	if len(tunnels) != 1 || tunnels[0].ID != savedTunnel.ID {
		t.Fatalf("unexpected listTunnels: %+v", tunnels)
	}

	syncOv := call[models.SyncOverview](t, "getSyncOverview", `{}`)
	if syncOv.ServerCount != 1 || syncOv.TunnelCount != 1 {
		t.Fatalf("unexpected getSyncOverview counts: %+v", syncOv)
	}

	_ = call[bool](t, "sftpCancelTransfer", `{"sessionId":"none"}`)

	latencies := call[[]models.ServerLatencyResult](t, "probeServersLatency", `{"serverIds":["`+srv.ID+`"]}`)
	if len(latencies) != 1 || latencies[0].ServerID != srv.ID {
		t.Fatalf("unexpected probeServersLatency: %+v", latencies)
	}

	snap := call[models.VaultSnapshotInfo](t, "createVaultSnapshot", `{"reason":"手动备份"}`)
	if snap.ID == "" || snap.ServerCount != 1 || snap.TunnelCount != 1 {
		t.Fatalf("unexpected createVaultSnapshot: %+v", snap)
	}
	snaps := call[[]models.VaultSnapshotInfo](t, "listVaultSnapshots", `{}`)
	if len(snaps) == 0 {
		t.Fatal("expected at least 1 vault snapshot")
	}

	if !call[bool](t, "deleteTunnel", `{"id":"`+savedTunnel.ID+`"}`) {
		t.Fatal("deleteTunnel returned false")
	}

	call[models.DiagnosticSummary](t, "getDiagnostics", `{"limit":50}`)
	if txt := call[string](t, "exportDiagnostics", `{"limit":50}`); strings.Contains(txt, "pw") && strings.Contains(txt, "password=pw") {
		t.Fatalf("diagnostics leak secret: %s", txt)
	}
	call[bool](t, "clearDiagnostics", `{}`)
	if s := call[models.DiagnosticSummary](t, "getDiagnostics", `{}`); s.ErrorCount != 0 {
		t.Fatalf("diagnostics not cleared: %+v", s)
	}

	schemas := call[[]json.RawMessage](t, "getSchemas", `{}`)
	if len(schemas) < 6 {
		t.Fatalf("expected >= 6 schemas in v2.2.0, got %d", len(schemas))
	}

	if bad := globalEngine.CallJSON("unlockOfficialSyncRelay", `{"code":"wrong"}`); strings.Contains(bad, `"ok":true`) {
		t.Fatalf("wrong code accepted: %s", bad)
	}
	call[models.SyncRelayStatus](t, "unlockOfficialSyncRelay", `{"code":"1001xxbox"}`)

	// checkUpdates may be offline; it must answer with a well-formed envelope.
	upd := globalEngine.CallJSON("checkForUpdates", `{}`)
	if !json.Valid([]byte(upd)) {
		t.Fatalf("checkUpdates invalid json: %s", upd)
	}
	if !updater.IsNewerVersion(testVersion, "2.5.5") || updater.IsNewerVersion(testVersion, "2.5.4") {
		t.Fatal("version comparison for 2.5.4 broken")
	}

	// v2.3.0 RPC smoke checks: App Proxy settings, testAppProxy, setipGetCacheStatus, setipSaveCombo, setipSaveServerConfig
	proxyRes := call[models.ProxyTestResult](t, "testAppProxy", `{}`)
	if proxyRes.OK || proxyRes.Message == "" {
		t.Fatalf("expected unconfigured testAppProxy result, got %+v", proxyRes)
	}
	cacheSt := call[models.SetipListCacheStatus](t, "setipGetCacheStatus", `{}`)
	if len(cacheSt.Provinces) != 34 {
		t.Fatalf("expected 34 provinces in setipGetCacheStatus, got %d", len(cacheSt.Provinces))
	}
	savedCombo := call[models.SetipComboPreset](t, "setipSaveCombo", `{"name":"两广","regions":["gd","gx"]}`)
	if savedCombo.ID == "" || savedCombo.ComboKey != "gd_gx" {
		t.Fatalf("unexpected setipSaveCombo: %+v", savedCombo)
	}
	savedSetipCfg := call[models.SetipServerConfig](t, "setipSaveServerConfig", `{"serverId":"`+srv.ID+`","mode":"local","rules":[{"ports":"80,443","regions":"gd,gx","enabled":true}]}`)
	if savedSetipCfg.ServerID != srv.ID || len(savedSetipCfg.Rules) != 1 {
		t.Fatalf("unexpected setipSaveServerConfig: %+v", savedSetipCfg)
	}
	if !call[bool](t, "setipDeleteCombo", `{"id":"`+savedCombo.ID+`"}`) {
		t.Fatal("setipDeleteCombo returned false")
	}

	// v2.4.0 RPC smoke checks: 4 built-in themes persistence & unknown theme fallback to "dark"
	initSettings := call[models.AppSettings](t, "getSettings", `{}`)
	if initSettings.Theme != models.ThemeDark {
		t.Fatalf("expected default theme %q, got %q", models.ThemeDark, initSettings.Theme)
	}
	for _, th := range []string{models.ThemeDark, models.ThemeMinimalLight, models.ThemeAppleGlass, models.ThemeCeladonJade} {
		initSettings.Theme = th
		b, _ := json.Marshal(initSettings)
		savedCfg := call[models.AppSettings](t, "saveSettings", string(b))
		if savedCfg.Theme != th {
			t.Fatalf("expected saved theme %q, got %q", th, savedCfg.Theme)
		}
		gotCfg := call[models.AppSettings](t, "getSettings", `{}`)
		if gotCfg.Theme != th {
			t.Fatalf("expected fetched theme %q, got %q", th, gotCfg.Theme)
		}
	}
	initSettings.Theme = "unknown_skin"
	b, _ := json.Marshal(initSettings)
	fallbackCfg := call[models.AppSettings](t, "saveSettings", string(b))
	if fallbackCfg.Theme != models.ThemeDark {
		t.Fatalf("expected fallback theme %q, got %q", models.ThemeDark, fallbackCfg.Theme)
	}

	// v2.5.0 RPC smoke checks: sessionProxyGetStatus, sessionProxySetEnabled(false), setip v2.5.0 scriptVersion fields
	proxySt := call[models.RemoteProxyStatus](t, "sessionProxyGetStatus", `{"sessionId":"sess-ios-1"}`)
	if proxySt.Enabled || proxySt.SessionID != "sess-ios-1" {
		t.Fatalf("unexpected initial sessionProxyGetStatus: %+v", proxySt)
	}
	proxyOff := call[models.RemoteProxyStatus](t, "sessionProxySetEnabled", `{"sessionId":"sess-ios-1","enabled":false,"injectEnv":true}`)
	if proxyOff.Enabled {
		t.Fatalf("expected disabled RemoteProxyStatus, got %+v", proxyOff)
	}
	savedSetipV250 := call[models.SetipServerConfig](t, "setipSaveServerConfig", `{"serverId":"`+srv.ID+`","mode":"local","rules":[{"ports":"443","regions":"china","enabled":true}],"lastPushedScriptVersion":"2.1.0"}`)
	if savedSetipV250.LastPushedScriptVersion != "2.1.0" {
		t.Fatalf("expected LastPushedScriptVersion 2.1.0, got %+v", savedSetipV250)
	}
}
