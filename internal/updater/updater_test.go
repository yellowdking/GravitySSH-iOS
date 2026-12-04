package updater

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestIsNewerVersion(t *testing.T) {
	cases := []struct {
		cur, latest string
		want        bool
	}{
		{"1.0.0", "1.1.0", true},
		{"v1.0.0", "v1.0.1", true},
		{"V1.0.0", "V1.1.0", true},
		{"1.2.0", "1.2.0", false},
		{"1.2.1", "1.2.0", false},
		{"1.2.1", "2.0.0", true},
		{"v1.2.1", "v2.0.0", true},
		{"2.0.0", "2.0.0", false},
		{"2.0.0", "1.9.9", false},
		{"2.0.0", "2.0.1", true},
		{"2.0.0", "10.0.0", true},
		{"2.0.0-rc.1", "2.0.0", true},
		{"2.0.0", "2.0.0-rc.1", false},
		{"1.9.0", "1.10.0", true},
		{"1.2.0-beta", "1.2.1", true},
		{"1.2.0-beta", "1.2.0", true},
		{"1.2.0", "1.2.0-beta", false},
		{"1.2.0-alpha.2", "1.2.0-alpha.10", true},
		{"1.2.0-rc.1", "1.2.0-beta.2", false},
		{"0.0.0-alpha", "", false},
		{"0.0.0-alpha", "invalid-tag", false},
	}
	for _, tc := range cases {
		if got := IsNewerVersion(tc.cur, tc.latest); got != tc.want {
			t.Errorf("IsNewerVersion(%q, %q) = %v, want %v", tc.cur, tc.latest, got, tc.want)
		}
	}
}

func TestCheckReleaseAtURLMatchesIPAAssets(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{
			"tag_name": "v2.0.0",
			"html_url": "https://github.com/yellowdking/GravitySSH-iOS/releases/tag/v2.0.0",
			"body": "iOS 2.0.0 release",
			"published_at": "2026-12-04T00:00:00Z",
			"assets": [
				{"name": "GravitySSH-iOS-v2.0.0-unsigned.ipa", "browser_download_url": "https://github.com/yellowdking/GravitySSH-iOS/releases/download/v2.0.0/GravitySSH-iOS-v2.0.0-unsigned.ipa"},
				{"name": "GravitySSH-iOS-v2.0.0-release.ipa", "browser_download_url": "https://github.com/yellowdking/GravitySSH-iOS/releases/download/v2.0.0/GravitySSH-iOS-v2.0.0-release.ipa"}
			]
		}`))
	}))
	defer srv.Close()

	res, err := checkReleaseAtURL(context.Background(), srv.URL, "1.2.1")
	if err != nil {
		t.Fatalf("checkReleaseAtURL failed: %v", err)
	}
	wantDL := "https://github.com/yellowdking/GravitySSH-iOS/releases/download/v2.0.0/GravitySSH-iOS-v2.0.0-release.ipa"
	if !res.HasUpdate || res.CurrentVersion != "1.2.1" || res.LatestVersion != "2.0.0" || res.DownloadURL != wantDL {
		t.Fatalf("unexpected update result: %+v", res)
	}

	resSame, err := checkReleaseAtURL(context.Background(), srv.URL, "2.0.0")
	if err != nil {
		t.Fatalf("checkReleaseAtURL(2.0.0) failed: %v", err)
	}
	if resSame.HasUpdate || resSame.LatestVersion != "2.0.0" {
		t.Fatalf("expected HasUpdate=false on 2.0.0 == v2.0.0, got %+v", resSame)
	}
}

func TestSelectReleaseAssetURLIPAPreferenceAndUntrustedRejection(t *testing.T) {
	fallback := "https://github.com/yellowdking/GravitySSH-iOS/releases/tag/v1.0.1"
	unsignedOnly := []ghAsset{
		{Name: "SHA256SUMS.txt", BrowserDownloadURL: "https://github.com/yellowdking/GravitySSH-iOS/releases/download/v1.0.1/SHA256SUMS.txt"},
		{Name: "GravitySSH-iOS-v1.0.1-unsigned.ipa", BrowserDownloadURL: "https://github.com/yellowdking/GravitySSH-iOS/releases/download/v1.0.1/GravitySSH-iOS-v1.0.1-unsigned.ipa"},
	}
	if got := selectReleaseAssetURL("ios", "arm64", unsignedOnly, fallback); got != unsignedOnly[1].BrowserDownloadURL {
		t.Fatalf("ios unsigned ipa fallback got %q", got)
	}
	if got := selectReleaseAssetURL("darwin", "arm64", unsignedOnly, fallback); got != unsignedOnly[1].BrowserDownloadURL {
		t.Fatalf("darwin ipa match got %q", got)
	}

	if isTrustedGitHubURL("https://github.com/yellowdking/GravitySSH/releases/tag/v1.5.0") {
		t.Fatal("desktop repo URL must not be accepted as GravitySSH-iOS release")
	}
	if !isTrustedGitHubURL("https://github.com/yellowdking/GravitySSH-iOS/releases/tag/v1.0.0") {
		t.Fatal("expected GravitySSH-iOS release URL to be trusted")
	}
}
