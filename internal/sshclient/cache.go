package sshclient

import (
	"bytes"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"golang.org/x/crypto/ssh"
)

var (
	customKnownHostsPathMu sync.RWMutex
	customKnownHostsPath   string
)

// SetKnownHostsPath overrides the global default known_hosts path so iOS sandbox
// paths (<dataDir>/ssh/known_hosts) are used across TOFU callbacks and cache management.
func SetKnownHostsPath(p string) {
	customKnownHostsPathMu.Lock()
	customKnownHostsPath = strings.TrimSpace(p)
	customKnownHostsPathMu.Unlock()
}

type SSHCacheEntry struct {
	ID          string `json:"id"`
	HostPort    string `json:"hostPort"`
	Host        string `json:"host"`
	Port        int    `json:"port"`
	KeyType     string `json:"keyType"`
	Algorithm   string `json:"algorithm"`
	Fingerprint string `json:"fingerprint"`
}

type SSHCacheInfo struct {
	Path           string          `json:"path"`
	Count          int             `json:"count"`
	Entries        []SSHCacheEntry `json:"entries"`
	KnownHostsPath string          `json:"knownHostsPath"`
	KnownHostCount int             `json:"knownHostCount"`
	DirCacheCount  int             `json:"dirCacheCount"`
}

type SSHCacheClearResult struct {
	Removed           int    `json:"removed"`
	RemovedKnownHosts int    `json:"removedKnownHosts"`
	ClearedDirCaches  int    `json:"clearedDirCaches"`
	Path              string `json:"path"`
	KnownHostsPath    string `json:"knownHostsPath"`
}

func DefaultKnownHostsPath() string {
	customKnownHostsPathMu.RLock()
	override := customKnownHostsPath
	customKnownHostsPathMu.RUnlock()
	if override != "" {
		return override
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	return filepath.Join(home, ".ssh", "known_hosts")
}

func (m *Manager) SetKnownHostsPath(p string) {
	trimmed := strings.TrimSpace(p)
	SetKnownHostsPath(trimmed)
	m.mu.Lock()
	if trimmed != "" {
		m.knownHostsPathFn = func() string { return trimmed }
	} else {
		m.knownHostsPathFn = nil
	}
	m.mu.Unlock()
}

func (m *Manager) knownHostsPath() string {
	if m != nil {
		m.mu.RLock()
		fn := m.knownHostsPathFn
		m.mu.RUnlock()
		if fn != nil {
			return fn()
		}
	}
	return getKnownHostsPathFunc()()
}

func CountKnownHosts(p string) int {
	if strings.TrimSpace(p) == "" {
		return 0
	}
	knownHostsMu.Lock()
	raw, err := os.ReadFile(p)
	knownHostsMu.Unlock()
	if err != nil {
		return 0
	}
	return countKnownHostsBytes(raw)
}

func countKnownHostsBytes(raw []byte) int {
	n := 0
	for _, l := range strings.Split(string(raw), "\n") {
		if t := strings.TrimSpace(l); t != "" && t[0] != '#' {
			n++
		}
	}
	return n
}

func ParseKnownHostsEntries(khPath string) []SSHCacheEntry {
	out := []SSHCacheEntry{}
	if strings.TrimSpace(khPath) == "" {
		return out
	}
	knownHostsMu.Lock()
	raw, err := os.ReadFile(khPath)
	knownHostsMu.Unlock()
	if err != nil || len(raw) == 0 {
		return out
	}
	txt := strings.ReplaceAll(string(raw), "\r\n", "\n")
	for idx, line := range strings.Split(txt, "\n") {
		s, e, ok := findHostFieldSpan(line)
		if !ok {
			continue
		}
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "@") {
			if sp := strings.IndexFunc(trimmed, unicode.IsSpace); sp > 0 {
				marker := trimmed[:sp]
				if marker == "@revoked" || marker == "@cert-authority" {
					continue
				}
			}
		}
		keyPart := strings.TrimSpace(line[e:])
		if keyPart == "" {
			continue
		}
		var algo, fp string
		if parsedKey, _, _, _, pErr := ssh.ParseAuthorizedKey([]byte(keyPart)); pErr == nil {
			algo = parsedKey.Type()
			fp = ssh.FingerprintSHA256(parsedKey)
		} else {
			fields := strings.Fields(keyPart)
			if len(fields) > 0 {
				algo = fields[0]
			}
			if len(fields) > 1 {
				fp = fields[1]
				if len(fp) > 32 {
					fp = fp[:32]
				}
			}
		}
		for pIdx, rawPat := range strings.Split(line[s:e], ",") {
			pat := strings.TrimSpace(rawPat)
			if pat == "" || strings.HasPrefix(pat, "!") {
				continue
			}
			host := pat
			port := 22
			hostPort := pat
			if !strings.HasPrefix(pat, "|1|") {
				if (strings.HasPrefix(pat, "[") && strings.Contains(pat, "]:")) || strings.Count(pat, ":") == 1 {
					if ph, pp, spErr := net.SplitHostPort(pat); spErr == nil {
						host = strings.Trim(ph, "[]")
						if pNum, nErr := strconv.Atoi(pp); nErr == nil && pNum > 0 {
							port = pNum
						}
					}
				} else {
					host = strings.Trim(pat, "[]")
				}
				hostPort = fmt.Sprintf("%s:%d", host, port)
			}
			out = append(out, SSHCacheEntry{
				ID:          fmt.Sprintf("%d-%d-%s", idx, pIdx, hostPort),
				HostPort:    hostPort,
				Host:        host,
				Port:        port,
				KeyType:     algo,
				Algorithm:   algo,
				Fingerprint: fp,
			})
		}
	}
	return out
}

func atomicWriteFile(filePath string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(filePath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".known_hosts.*.tmp")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpPath)
		}
	}()

	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	_ = tmp.Chmod(perm)
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := renameWithRetry(tmpPath, filePath); err != nil {
		return err
	}
	cleanup = false
	return nil
}

func renameWithRetry(oldPath, newPath string) error {
	err := os.Rename(oldPath, newPath)
	if err == nil || runtime.GOOS != "windows" {
		return err
	}
	for _, delay := range []time.Duration{
		10 * time.Millisecond,
		20 * time.Millisecond,
		40 * time.Millisecond,
		80 * time.Millisecond,
	} {
		time.Sleep(delay)
		err = os.Rename(oldPath, newPath)
		if err == nil {
			return nil
		}
	}
	return err
}

func removeHostFromFile(filePath, host string, port int) (int, error) {
	raw, err := os.ReadFile(filePath)
	if err != nil {
		if os.IsNotExist(err) {
			return 0, nil
		}
		return 0, err
	}
	eol := "\n"
	if bytes.Contains(raw, []byte("\r\n")) {
		eol = "\r\n"
	}
	txt := strings.ReplaceAll(string(raw), "\r\n", "\n")
	tailNL := strings.HasSuffix(txt, "\n")
	if txt = strings.TrimSuffix(txt, "\n"); txt == "" {
		return 0, nil
	}
	pt := port
	if pt <= 0 {
		pt = 22
	}
	targets, removed := []string{host, fmt.Sprintf("[%s]:%d", host, pt)}, 0
	var keptLines []string
	for _, line := range strings.Split(txt, "\n") {
		s, e, ok := findHostFieldSpan(line)
		if !ok {
			keptLines = append(keptLines, line)
			continue
		}
		var kept []string
		hit := false
		for _, pat := range strings.Split(line[s:e], ",") {
			if strings.TrimSpace(pat) == host || matchesKnownHostPattern(pat, host, port, targets) {
				hit = true
			} else {
				kept = append(kept, pat)
			}
		}
		if !hit {
			keptLines = append(keptLines, line)
		} else if removed++; len(kept) > 0 {
			keptLines = append(keptLines, line[:s]+strings.Join(kept, ",")+line[e:])
		}
	}
	if removed == 0 {
		return 0, nil
	}
	out := strings.Join(keptLines, eol)
	if len(keptLines) > 0 && tailNL {
		out += eol
	}
	return removed, atomicWriteFile(filePath, []byte(out), 0o600)
}

func ClearKnownHostsHost(khPath, host string, port int) (int, error) {
	rawTrim := strings.TrimSpace(host)
	nh, np := normalizeHostAndPort(host, port)
	if strings.HasPrefix(rawTrim, "|1|") {
		nh = rawTrim
	}
	if nh == "" {
		return 0, errors.New("请输入要清理的主机地址或 IP")
	}
	if khPath == "" {
		return 0, nil
	}
	knownHostsMu.Lock()
	defer knownHostsMu.Unlock()
	n, err := removeHostFromFile(khPath, nh, np)
	if err != nil {
		return 0, fmt.Errorf("清理 known_hosts 失败: %w", err)
	}
	if oldN, e := removeHostFromFile(khPath+".old", nh, np); e == nil {
		n += oldN
	}
	return n, nil
}

// MigrateKnownHostPort atomically pins host keys collected from host:oldPort (plus verifiedKey)
// under host:newPort, stripping any stale patterns for host:newPort without touching @revoked entries.
func MigrateKnownHostPort(khPath, host string, oldPort, newPort int, verifiedKey ssh.PublicKey) error {
	if strings.TrimSpace(khPath) == "" {
		return nil
	}
	nh, _ := normalizeHostAndPort(host, 0)
	if nh == "" {
		return errors.New("无效的主机地址")
	}
	oldPt := defaultPort(oldPort)
	newPt := defaultPort(newPort)

	oldTargets, _, _, ok1 := knownHostTargets(net.JoinHostPort(nh, strconv.Itoa(oldPt)))
	newTargets, newRecordToken, _, ok2 := knownHostTargets(net.JoinHostPort(nh, strconv.Itoa(newPt)))
	if !ok1 || !ok2 {
		return errors.New("无效的主机端口")
	}

	knownHostsMu.Lock()
	defer knownHostsMu.Unlock()

	raw, err := os.ReadFile(khPath)
	if err != nil && !os.IsNotExist(err) {
		return err
	}

	eol := "\n"
	if bytes.Contains(raw, []byte("\r\n")) {
		eol = "\r\n"
	}

	var (
		collected []ssh.PublicKey
		keptLines []string
	)
	addKey := func(k ssh.PublicKey) {
		if k == nil {
			return
		}
		b := k.Marshal()
		for _, cur := range collected {
			if bytes.Equal(cur.Marshal(), b) {
				return
			}
		}
		collected = append(collected, k)
	}
	addKey(verifiedKey)

	if len(raw) > 0 {
		txt := strings.TrimSuffix(strings.ReplaceAll(string(raw), "\r\n", "\n"), "\n")
		if txt != "" {
			for _, line := range strings.Split(txt, "\n") {
				s, e, ok := findHostFieldSpan(line)
				if !ok {
					keptLines = append(keptLines, line)
					continue
				}
				trimmed := strings.TrimSpace(line)
				marker := ""
				if strings.HasPrefix(trimmed, "@") {
					if sp := strings.IndexFunc(trimmed, unicode.IsSpace); sp > 0 {
						marker = trimmed[:sp]
					}
				}
				if marker == "@revoked" || marker == "@cert-authority" {
					keptLines = append(keptLines, line)
					continue
				}

				keyPart := strings.TrimSpace(line[e:])
				var parsedKey ssh.PublicKey
				if keyPart != "" {
					if pk, _, _, _, pErr := ssh.ParseAuthorizedKey([]byte(keyPart)); pErr == nil {
						parsedKey = pk
					}
				}

				pats := strings.Split(line[s:e], ",")
				matchedOld := false
				negatedOld := false
				var keptPats []string
				strippedNew := false

				for _, pat := range pats {
					tp := strings.TrimSpace(pat)
					if strings.HasPrefix(tp, "!") {
						if matchesKnownHostPattern(tp[1:], nh, oldPt, oldTargets) {
							negatedOld = true
						}
						keptPats = append(keptPats, pat)
						continue
					}
					if matchesKnownHostPattern(tp, nh, oldPt, oldTargets) {
						matchedOld = true
					}
					if matchesKnownHostPattern(tp, nh, newPt, newTargets) {
						strippedNew = true
						continue
					}
					keptPats = append(keptPats, pat)
				}

				if matchedOld && !negatedOld && parsedKey != nil {
					addKey(parsedKey)
				}

				if !strippedNew {
					keptLines = append(keptLines, line)
				} else if len(keptPats) > 0 {
					keptLines = append(keptLines, line[:s]+strings.Join(keptPats, ",")+line[e:])
				}
			}
		}
	}

	if len(collected) == 0 {
		return nil
	}
	for _, k := range collected {
		keptLines = append(keptLines, newRecordToken+" "+strings.TrimSpace(string(ssh.MarshalAuthorizedKey(k))))
	}
	out := strings.Join(keptLines, eol) + eol
	if err := atomicWriteFile(khPath, []byte(out), 0o600); err != nil {
		return err
	}
	_, _ = removeHostFromFile(khPath+".old", nh, newPt)
	return nil
}

func ClearAllKnownHosts(khPath string) (int, error) {
	if khPath == "" {
		return 0, nil
	}
	knownHostsMu.Lock()
	defer knownHostsMu.Unlock()
	n := 0
	if raw, err := os.ReadFile(khPath); err == nil {
		n += countKnownHostsBytes(raw)
		if len(raw) > 0 {
			if _, e := os.Stat(khPath + ".gssh.bak"); os.IsNotExist(e) {
				_ = atomicWriteFile(khPath+".gssh.bak", raw, 0o600)
			}
		}
		if err = atomicWriteFile(khPath, []byte{}, 0o600); err != nil {
			return 0, fmt.Errorf("清空 known_hosts 失败: %w", err)
		}
	} else if !os.IsNotExist(err) {
		return 0, fmt.Errorf("读取 known_hosts 失败: %w", err)
	}
	if oldRaw, err := os.ReadFile(khPath + ".old"); err == nil {
		n += countKnownHostsBytes(oldRaw)
		_ = atomicWriteFile(khPath+".old", []byte{}, 0o600)
	}
	return n, nil
}

func (m *Manager) clearSessionCaches(host string) int {
	nh, _ := normalizeHostAndPort(host, 0)
	m.mu.RLock()
	defer m.mu.RUnlock()
	n := 0
	for _, s := range m.sessions {
		s.mu.Lock()
		if nh == "" || strings.EqualFold(strings.TrimSpace(s.info.Host), nh) {
			n += len(s.dirCache)
			s.dirCache = map[string]dirCacheEntry{}
			s.dirCacheGen++
			s.prevCPU, s.prevNet, s.prevSampleAt = nil, nil, time.Time{}
			s.cachedCores, s.gpuChecked, s.hasGPU = 0, false, false
		}
		s.mu.Unlock()
	}
	return n
}

func (m *Manager) GetSSHCacheInfo() SSHCacheInfo {
	p, dirs := m.knownHostsPath(), 0
	m.mu.RLock()
	for _, s := range m.sessions {
		s.mu.Lock()
		dirs += len(s.dirCache)
		s.mu.Unlock()
	}
	m.mu.RUnlock()
	entries := ParseKnownHostsEntries(p)
	cnt := CountKnownHosts(p)
	return SSHCacheInfo{
		Path:           p,
		Count:          cnt,
		Entries:        entries,
		KnownHostsPath: p,
		KnownHostCount: cnt,
		DirCacheCount:  dirs,
	}
}

func (m *Manager) ClearSSHHostCache(host string, port int) (SSHCacheClearResult, error) {
	p := m.knownHostsPath()
	n, err := ClearKnownHostsHost(p, host, port)
	if err != nil {
		return SSHCacheClearResult{Path: p, KnownHostsPath: p}, err
	}
	dc := m.clearSessionCaches(host)
	return SSHCacheClearResult{
		Removed:           n,
		RemovedKnownHosts: n,
		ClearedDirCaches:  dc,
		Path:              p,
		KnownHostsPath:    p,
	}, nil
}

func (m *Manager) ClearAllSSHCache() (SSHCacheClearResult, error) {
	p := m.knownHostsPath()
	n, err := ClearAllKnownHosts(p)
	if err != nil {
		return SSHCacheClearResult{Path: p, KnownHostsPath: p}, err
	}
	dc := m.clearSessionCaches("")
	return SSHCacheClearResult{
		Removed:           n,
		RemovedKnownHosts: n,
		ClearedDirCaches:  dc,
		Path:              p,
		KnownHostsPath:    p,
	}, nil
}
