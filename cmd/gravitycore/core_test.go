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

const testVersion = "2.1.0"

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

	srv := call[models.ServerView](t, "saveServer", `{"name":"Edge","group":"HK","host":"198.51.100.10","port":2222,"username":"ubuntu","authType":"password","password":"pw"}`)
	if srv.ID == "" || !srv.HasPassword {
		t.Fatalf("bad server: %+v", srv)
	}

	call[models.DiagnosticSummary](t, "getDiagnostics", `{"limit":50}`)
	if txt := call[string](t, "exportDiagnostics", `{"limit":50}`); strings.Contains(txt, "pw") && strings.Contains(txt, "password=pw") {
		t.Fatalf("diagnostics leak secret: %s", txt)
	}
	call[bool](t, "clearDiagnostics", `{}`)
	if s := call[models.DiagnosticSummary](t, "getDiagnostics", `{}`); s.ErrorCount != 0 {
		t.Fatalf("diagnostics not cleared: %+v", s)
	}

	var schemas []json.RawMessage
	schemas = call[[]json.RawMessage](t, "getSchemas", `{}`)
	if len(schemas) == 0 {
		t.Fatal("no schemas")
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
	if !updater.IsNewerVersion(testVersion, "2.1.1") || updater.IsNewerVersion(testVersion, "2.1.0") {
		t.Fatal("version comparison for 2.1.0 broken")
	}
}
