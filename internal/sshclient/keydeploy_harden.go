package sshclient

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"golang.org/x/crypto/ssh"
)

func generateDeployToken() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return fmt.Sprintf("%016x", time.Now().UnixNano())
	}
	return hex.EncodeToString(b[:])
}

func buildRootWrapperCommand(rootScript, token string, newPort, oldPort int, targetUser string, hasPassword bool) string {
	user := strings.TrimSpace(targetUser)
	if user == "" {
		user = "root"
	}
	hasPwFlag := "0"
	if hasPassword {
		hasPwFlag = "1"
	}
	wrapper := `if [ "$(id -u)" -eq 0 ]; then
  exec sh -c "$1" _ "$2" "$3" "$4" "$5"
fi
if ! command -v sudo >/dev/null 2>&1; then
  echo "ERR_NO_SUDO" >&2; exit 31
fi
if sudo -n true </dev/null >/dev/null 2>&1; then
  exec sudo -n -- sh -c "$1" _ "$2" "$3" "$4" "$5"
fi
if [ "$6" != "1" ]; then
  echo "ERR_SUDO_PASS_REQUIRED" >&2; exit 32
fi
exec sudo -S -p "" -- sh -c "$1" _ "$2" "$3" "$4" "$5"`
	return fmt.Sprintf(
		"env LC_ALL=C sh -c %s _ %s %s %s %s %s %s",
		shellQuote(wrapper),
		shellQuote(rootScript),
		shellQuote(token),
		shellQuote(strconv.Itoa(newPort)),
		shellQuote(user),
		shellQuote(strconv.Itoa(oldPort)),
		hasPwFlag,
	)
}

func execRootScript(
	ctx context.Context,
	client *ssh.Client,
	rootScript, token string,
	newPort, oldPort int,
	srv *models.ServerConfig,
	timeout time.Duration,
) ([]byte, error) {
	hasPw := srv.Password != ""
	cmd := buildRootWrapperCommand(rootScript, token, newPort, oldPort, srv.Username, hasPw)
	var stdinBuf []byte
	if hasPw {
		stdinBuf = make([]byte, len(srv.Password)+1)
		copy(stdinBuf, srv.Password)
		stdinBuf[len(srv.Password)] = '\n'
		defer clear(stdinBuf)
	}
	return runSSHExecWithStdin(ctx, client, cmd, stdinBuf, timeout, true)
}

func mapHardeningExecError(out []byte, runErr error, newPort int) string {
	txt := strings.TrimSpace(string(out))
	var exitErr *ssh.ExitError
	if errors.As(runErr, &exitErr) {
		switch exitErr.ExitStatus() {
		case 31:
			return "需要 root 或 sudo 权限"
		case 32:
			return "需要 sudo 密码"
		case 43:
			return fmt.Sprintf("端口 %d 已被占用", newPort)
		case 44:
			return "未找到 sshd 服务配置"
		case 45:
			return "配置校验失败，已回滚"
		case 46:
			return "安全策略未生效，已回滚"
		case 47:
			return "重启 SSH 服务失败，已回滚"
		}
	}
	low := strings.ToLower(txt)
	if strings.Contains(txt, "ERR_NO_SUDO") {
		return "需要 root 或 sudo 权限"
	}
	if strings.Contains(txt, "ERR_SUDO_PASS_REQUIRED") {
		return "需要 sudo 密码"
	}
	if strings.Contains(low, "sorry, try again") || strings.Contains(low, "incorrect password") || strings.Contains(low, "authentication failure") {
		return "sudo 验证失败"
	}
	return formatExecError("加固配置失败", out, runErr, 180).Error()
}

func formatClearOldKeysRollbackMessage(rbOut []byte, rbErr error) string {
	if rbErr == nil {
		return "清理原有密钥失败，已回滚"
	}
	detail := strings.TrimSpace(string(rbOut))
	if detail == "" {
		detail = rbErr.Error()
	}
	return fmt.Sprintf("清理原有密钥失败，回滚异常: %s", tailUTF8Safe(detail, 120))
}

func formatPostProbeRollbackMessage(newPort, oldPort int, rbOut []byte, rbErr error) string {
	portChanged := newPort > 0 && newPort != oldPort
	if rbErr == nil {
		if portChanged {
			return fmt.Sprintf("端口 %d 未连通，已回滚（请先放行防火墙/安全组）", newPort)
		}
		return "密钥复核失败，已回滚"
	}
	detail := strings.TrimSpace(string(rbOut))
	if detail == "" {
		detail = rbErr.Error()
	}
	if portChanged {
		return fmt.Sprintf("端口 %d 未连通，回滚异常: %s", newPort, tailUTF8Safe(detail, 120))
	}
	return fmt.Sprintf("密钥复核失败，回滚异常: %s", tailUTF8Safe(detail, 120))
}

func (m *Manager) probeKeyAuthOnce(
	ctx context.Context,
	srv *models.ServerConfig,
	keyID string,
	port int,
	expectedHostKey ssh.PublicKey,
	dialTimeout time.Duration,
) error {
	probeCfg := *srv
	probeCfg.Port = port
	probeCfg.AuthType = models.AuthKey
	probeCfg.SSHKeyID = keyID
	probeCfg.Password = ""
	if sec := int(dialTimeout / time.Second); sec > 0 {
		probeCfg.TimeoutSeconds = sec
	} else {
		probeCfg.TimeoutSeconds = 1
	}
	pCtx, cancel := context.WithTimeout(ctx, dialTimeout)
	probeRes, err := dialServerWithExpectedHostKey(pCtx, &probeCfg, m.store, expectedHostKey)
	cancel()
	if err != nil {
		return err
	}
	defer probeRes.Close()
	_, err = runSSHExec(ctx, probeRes.Client, "true", keyDeployProbeExecTimeout, true)
	return err
}

func (m *Manager) probePostHardening(
	ctx context.Context,
	srv *models.ServerConfig,
	keyID string,
	finalPort int,
	expectedHostKey ssh.PublicKey,
) error {
	var lastErr error
	postProbeTimeout := getKeyDeployPostProbeDialTimeout()
	for attempt := 0; attempt < 3; attempt++ {
		start := time.Now()
		err := m.probeKeyAuthOnce(ctx, srv, keyID, finalPort, expectedHostKey, postProbeTimeout)
		if err == nil {
			return nil
		}
		lastErr = err
		if ctx.Err() != nil || errors.Is(err, context.DeadlineExceeded) || time.Since(start) >= postProbeTimeout/2 {
			break
		}
		if attempt < 2 {
			t := time.NewTimer(350 * time.Millisecond)
			select {
			case <-ctx.Done():
				t.Stop()
				return ctx.Err()
			case <-t.C:
			}
		}
	}
	return lastErr
}
