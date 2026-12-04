package sshclient

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"golang.org/x/crypto/ssh"
)

var (
	keyDeployDialTimeout          = 20 * time.Second
	keyDeployExecTimeout          = 15 * time.Second
	keyDeployProbeTimeout         = 15 * time.Second
	keyDeployProbeExecTimeout     = 5 * time.Second
	keyDeployHardenTimeout        = 45 * time.Second
	keyDeployPostProbeDialTimeout = 8 * time.Second
	keyDeployRollbackTimeout      = 25 * time.Second
)

func getKeyDeployExecTimeout() time.Duration {
	probeTimeoutMu.RLock()
	defer probeTimeoutMu.RUnlock()
	return keyDeployExecTimeout
}

func setKeyDeployExecTimeout(d time.Duration) time.Duration {
	probeTimeoutMu.Lock()
	prev := keyDeployExecTimeout
	keyDeployExecTimeout = d
	probeTimeoutMu.Unlock()
	return prev
}

func getKeyDeployPostProbeDialTimeout() time.Duration {
	probeTimeoutMu.RLock()
	defer probeTimeoutMu.RUnlock()
	return keyDeployPostProbeDialTimeout
}

func setKeyDeployPostProbeDialTimeout(d time.Duration) time.Duration {
	probeTimeoutMu.Lock()
	prev := keyDeployPostProbeDialTimeout
	keyDeployPostProbeDialTimeout = d
	probeTimeoutMu.Unlock()
	return prev
}

func sanitizeAuthorizedPublicKey(raw string) (string, error) {
	if strings.ContainsAny(raw, "\x00\r\n") {
		return "", errors.New("公钥格式无效：不支持包含空字符或换行符的公钥")
	}
	pubKey := strings.TrimSpace(raw)
	if pubKey == "" {
		return "", errors.New("所选密钥缺少有效公钥内容")
	}
	parsedKey, _, options, rest, err := ssh.ParseAuthorizedKey([]byte(pubKey))
	if err != nil {
		return "", fmt.Errorf("公钥格式无效：%w", err)
	}
	if len(options) > 0 {
		return "", errors.New("公钥格式无效：不允许包含 authorized_keys 选项前缀")
	}
	if len(bytes.TrimSpace(rest)) > 0 {
		return "", errors.New("公钥格式无效：仅支持单个标准公钥")
	}
	clean := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(parsedKey)))
	if clean == "" || strings.ContainsAny(clean, "\x00\r\n") {
		return "", errors.New("公钥格式无效")
	}
	return clean, nil
}

func buildKeyDeployCommand(cleanPubKey string) string {
	script := `umask 077
h=$(cd ~ && pwd -P 2>/dev/null || printf '%s' "$HOME")
[ -n "$h" ] && [ "$h" != "/" ] && chmod go-w -- "$h" 2>/dev/null || true
d=~/.ssh
ak="$d/authorized_keys"
pub="$1"
mkdir -p -- "$d" && chmod 700 -- "$d" || exit 1
lockdir=""
if command -v flock >/dev/null 2>&1; then
  exec 9>"$d/.authorized_keys.gssh.lock"
  i=0
  while ! flock -n 9 2>/dev/null; do
    [ "$i" -ge 100 ] && { echo "无法获取写锁" >&2; exit 1; }
    if sleep 0.1 2>/dev/null; then i=$((i + 1)); else i=$((i + 10)); fi
  done
else
  lockdir="$d/.authorized_keys.gssh.lockdir"
  i=0
  while ! mkdir -- "$lockdir" 2>/dev/null; do
    [ "$i" -ge 100 ] && { echo "无法获取写锁" >&2; exit 1; }
    if sleep 0.1 2>/dev/null; then i=$((i + 1)); else i=$((i + 10)); fi
  done
fi
tmp="$d/.authorized_keys.gssh.tmp.$$"
trap 'rm -f -- "$tmp"; [ -n "$lockdir" ] && rmdir -- "$lockdir" 2>/dev/null || true' EXIT INT TERM HUP
if [ -f "$ak" ] && grep -qxF -- "$pub" "$ak" 2>/dev/null; then
  chmod 600 -- "$ak"
  command -v restorecon >/dev/null 2>&1 && restorecon -Rv -- "$d" >/dev/null 2>&1 || true
  exit 0
fi
if [ -f "$ak" ]; then
  cat -- "$ak" > "$tmp" || exit 1
  if [ -s "$tmp" ] && [ -n "$(tail -c 1 "$tmp" 2>/dev/null)" ]; then
    printf '\n' >> "$tmp" || exit 1
  fi
else
  : > "$tmp" || exit 1
fi
printf '%s\n' "$pub" >> "$tmp" || exit 1
chmod 600 -- "$tmp" && mv -f -- "$tmp" "$ak" || exit 1
command -v restorecon >/dev/null 2>&1 && restorecon -Rv -- "$d" >/dev/null 2>&1 || true`
	return fmt.Sprintf("env LC_ALL=C sh -c %s _ %s", shellQuote(script), shellQuote(cleanPubKey))
}

func buildClearOldKeysCommand(token, cleanPubKey string) string {
	return fmt.Sprintf("env LC_ALL=C sh -c %s _ %s %s", shellQuote(sshClearOldKeysScript), shellQuote(token), shellQuote(cleanPubKey))
}

func buildRestoreOldKeysCommand(token string) string {
	return fmt.Sprintf("env LC_ALL=C sh -c %s _ %s", shellQuote(sshRestoreOldKeysScript), shellQuote(token))
}

func buildCleanupOldKeysBackupCommand(token string) string {
	return fmt.Sprintf("env LC_ALL=C sh -c %s _ %s", shellQuote(sshCleanupOldKeysBackupScript), shellQuote(token))
}

func formatKeyDeploySuccessMessage(newPort, finalPort int, clearOldKeys bool) string {
	switch {
	case newPort > 0 && clearOldKeys:
		return fmt.Sprintf("已部署 · 端口 %d · 已清除旧密钥", finalPort)
	case newPort > 0:
		return fmt.Sprintf("已部署 · 端口 %d", finalPort)
	case clearOldKeys:
		return "已部署 · 已清除旧密钥"
	default:
		return "已部署"
	}
}

func (m *Manager) DeploySSHKeyToServers(
	ctx context.Context,
	keyID string,
	serverIDs []string,
	newPort int,
	clearOldKeys bool,
) ([]models.KeyDeployResult, error) {
	if newPort != 0 && (newPort < 1 || newPort > 65535) {
		return nil, errors.New("端口无效 (1-65535)")
	}
	keyRec, err := m.store.GetSSHKeyInternal(keyID)
	if err != nil {
		return nil, err
	}
	pubKey, err := sanitizeAuthorizedPublicKey(keyRec.PublicKey)
	if err != nil {
		return nil, err
	}

	uniqueIDs := make([]string, 0, len(serverIDs))
	seen := make(map[string]bool)
	for _, id := range serverIDs {
		id = strings.TrimSpace(id)
		if id != "" && !seen[id] {
			seen[id] = true
			uniqueIDs = append(uniqueIDs, id)
		}
	}
	if len(uniqueIDs) == 0 {
		return nil, errors.New("请至少选择一台目标服务器")
	}

	var (
		hostLocksMu sync.Mutex
		hostLocks   = make(map[string]*sync.Mutex)
	)
	getHostLock := func(host string) *sync.Mutex {
		nh, _ := normalizeHostAndPort(host, 0)
		if nh == "" {
			nh = strings.ToLower(strings.TrimSpace(host))
		}
		hostLocksMu.Lock()
		mu := hostLocks[nh]
		if mu == nil {
			mu = &sync.Mutex{}
			hostLocks[nh] = mu
		}
		hostLocksMu.Unlock()
		return mu
	}

	results := make([]models.KeyDeployResult, len(uniqueIDs))
	sem := make(chan struct{}, 4)
	var wg sync.WaitGroup

	for i, sid := range uniqueIDs {
		wg.Add(1)
		go func(idx int, serverID string) {
			defer wg.Done()
			srv, err := m.store.GetServerInternal(serverID)
			if err != nil {
				results[idx] = models.KeyDeployResult{
					ServerID:   serverID,
					ServerName: serverID,
					OK:         false,
					Message:    "服务器配置不存在",
				}
				return
			}
			hMu := getHostLock(srv.Host)
			hMu.Lock()
			defer hMu.Unlock()

			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-ctx.Done():
				results[idx] = models.KeyDeployResult{
					ServerID:   srv.ID,
					ServerName: srv.Name,
					OK:         false,
					Message:    "部署已取消",
				}
				return
			}
			results[idx] = m.deployKeyToOneServer(ctx, srv, keyID, pubKey, newPort, clearOldKeys)
		}(i, sid)
	}
	wg.Wait()
	return results, nil
}

func (m *Manager) deployKeyToOneServer(
	ctx context.Context,
	srv *models.ServerConfig,
	keyID, pubKey string,
	newPort int,
	clearOldKeys bool,
) models.KeyDeployResult {
	res := models.KeyDeployResult{
		ServerID:   srv.ID,
		ServerName: srv.Name,
	}
	oldPort := defaultPort(srv.Port)
	finalPort := oldPort
	if newPort > 0 {
		finalPort = newPort
	}

	dialTimeout := keyDeployDialTimeout
	if srv.TimeoutSeconds > 0 {
		if t := time.Duration(srv.TimeoutSeconds) * time.Second; t > 0 {
			dialTimeout = t
		}
	}
	dialCtx, cancelDial := context.WithTimeout(ctx, dialTimeout)
	dialRes, err := DialServer(dialCtx, srv, m.store)
	cancelDial()
	if err != nil {
		res.Message = fmt.Sprintf("连接失败: %v", err)
		return res
	}
	stopClose := context.AfterFunc(ctx, dialRes.Close)
	defer func() {
		stopClose()
		dialRes.Close()
	}()

	// Step A: Install authorized_keys over conn1 while keeping conn1 open.
	execTimeout := getKeyDeployExecTimeout()
	if out, runErr := runSSHExec(ctx, dialRes.Client, buildKeyDeployCommand(pubKey), execTimeout, true); runErr != nil {
		res.Message = formatExecError("写入公钥失败", out, runErr, 180).Error()
		return res
	}

	// Step B: Mandatory pre-hardening fresh key-auth probe against host:oldPort.
	if err := m.probeKeyAuthOnce(ctx, srv, keyID, oldPort, dialRes.PeerHostKey, keyDeployProbeTimeout); err != nil {
		if ctx.Err() != nil {
			res.Message = "部署已取消"
		} else {
			res.Message = "密钥验证失败，未修改服务配置"
		}
		return res
	}

	// Disarm parent ctx auto-close before mutating sshd_config so Step E rollback can always use conn1.
	stopClose()

	// Step C & D: Apply sshd key-only hardening + optional port migration.
	token := generateDeployToken()
	if out, hErr := execRootScript(ctx, dialRes.Client, sshHardeningApplyScript, token, newPort, oldPort, srv, keyDeployHardenTimeout); hErr != nil {
		res.Message = mapHardeningExecError(out, hErr, newPort)
		return res
	}

	// Step D2: Optionally back up and prune ~/.ssh/authorized_keys (+ authorized_keys2) to only pubKey.
	if clearOldKeys {
		if _, pruneErr := runSSHExec(ctx, dialRes.Client, buildClearOldKeysCommand(token, pubKey), execTimeout, true); pruneErr != nil {
			rbCtx, cancelRb := context.WithTimeout(context.Background(), keyDeployRollbackTimeout)
			akRbOut, akRbErr := runSSHExec(rbCtx, dialRes.Client, buildRestoreOldKeysCommand(token), keyDeployRollbackTimeout, true)
			rbOut, rbErr := execRootScript(rbCtx, dialRes.Client, sshHardeningRollbackScript, token, newPort, oldPort, srv, keyDeployRollbackTimeout)
			cancelRb()
			if rbErr == nil && akRbErr != nil {
				rbOut, rbErr = akRbOut, akRbErr
			}
			res.Message = formatClearOldKeysRollbackMessage(rbOut, rbErr)
			return res
		}
	}

	// Step E: Post-hardening live probe against host:finalPort; rollback on failure.
	if err := m.probePostHardening(ctx, srv, keyID, finalPort, dialRes.PeerHostKey); err != nil {
		rbCtx, cancelRb := context.WithTimeout(context.Background(), keyDeployRollbackTimeout)
		var akRbOut []byte
		var akRbErr error
		if clearOldKeys {
			akRbOut, akRbErr = runSSHExec(rbCtx, dialRes.Client, buildRestoreOldKeysCommand(token), keyDeployRollbackTimeout, true)
		}
		rbOut, rbErr := execRootScript(rbCtx, dialRes.Client, sshHardeningRollbackScript, token, newPort, oldPort, srv, keyDeployRollbackTimeout)
		cancelRb()
		if rbErr == nil && akRbErr != nil {
			rbOut, rbErr = akRbOut, akRbErr
		}
		res.Message = formatPostProbeRollbackMessage(newPort, oldPort, rbOut, rbErr)
		return res
	}

	// Best-effort backup cleanup over conn1 before closing.
	cleanCtx, cancelClean := context.WithTimeout(context.Background(), 10*time.Second)
	if clearOldKeys {
		_, _ = runSSHExec(cleanCtx, dialRes.Client, buildCleanupOldKeysBackupCommand(token), 10*time.Second, true)
	}
	_, _ = execRootScript(cleanCtx, dialRes.Client, sshHardeningCleanupScript, token, newPort, oldPort, srv, 10*time.Second)
	cancelClean()
	dialRes.Close()

	// Step F: Sync known_hosts port migration and hardened Vault ServerConfig.
	if newPort > 0 && newPort != oldPort {
		_ = MigrateKnownHostPort(m.knownHostsPath(), srv.Host, oldPort, newPort, dialRes.PeerHostKey)
	}
	if err := m.store.ApplyHardenedKeyDeploy(srv.ID, keyID, newPort); err != nil {
		res.Message = fmt.Sprintf("更新本地配置失败: %v", err)
		return res
	}
	res.OK = true
	res.Message = formatKeyDeploySuccessMessage(newPort, finalPort, clearOldKeys)
	return res
}
