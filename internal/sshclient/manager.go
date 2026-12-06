package sshclient

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/uuid"
	"github.com/pkg/sftp"
	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/vault"
	"golang.org/x/crypto/ssh"
)

type EventSink interface {
	Emit(eventName string, data ...any)
}

// TerminalDataSink is an optional fast-path interface implemented by EventSink
// to receive raw PTY bytes directly without intermediate Base64 encode/decode churn.
type TerminalDataSink interface {
	EmitTerminalData(sessionID string, chunk []byte)
}

type dirCacheEntry struct {
	entries   []models.SFTPFileEntry
	fetchedAt time.Time
	lastSeq   uint64
}

type sftpInitFlight struct {
	done    chan struct{}
	client  *sftp.Client
	err     error
	dialRes *DialResult
}

type cpuSample struct {
	total uint64
	idle  uint64
}

type netSample struct {
	rx uint64
	tx uint64
}

type sessionState struct {
	mu                    sync.Mutex
	writeMu               sync.Mutex
	statusMu              sync.Mutex
	terminalStatusEmitted bool
	info                  models.SessionInfo
	cancelDial            context.CancelFunc
	pendingDial           *DialResult
	dialRes               *DialResult
	sshSession            *ssh.Session
	stdin                 io.WriteCloser
	sftpClient            *sftp.Client
	sftpInit              *sftpInitFlight
	recorder              *CommandRecorder
	stopCh                chan struct{}
	closed                bool
	userClosed            bool
	lastCols              int
	lastRows              int
	currentDir            string
	dirCache              map[string]dirCacheEntry
	dirCacheGen           uint64
	dirCacheSeq           uint64
	prevCPU               *cpuSample
	prevNet               *netSample
	prevSampleAt          time.Time
	cachedCores           int
	gpuChecked            bool
	hasGPU                bool
	metricsInFlight       atomic.Bool
	keepAliveInFlight     atomic.Bool
	keepAliveStartedAt    atomic.Int64
	rttProbeInFlight      atomic.Bool
	sshSameFSChecked      bool
	sshSameFS             bool
	bgWg                  sync.WaitGroup
}

type Manager struct {
	mu                sync.RWMutex
	store             *vault.Store
	events            EventSink
	sessions          map[string]*sessionState
	dirWarmupInFlight sync.Map
	sftpDial          func(sessionID string) (*sftp.Client, error)
	knownHostsPathFn  func() string
	suspended         atomic.Bool
	resumeSeq         atomic.Uint64
}

func NewManager(store *vault.Store, events EventSink) *Manager {
	return &Manager{
		store:    store,
		events:   events,
		sessions: make(map[string]*sessionState),
	}
}

func (m *Manager) emit(event string, payload any) {
	if m.events != nil {
		m.events.Emit(event, payload)
	}
}

func (m *Manager) emitTerminalData(sessionID string, chunk []byte) {
	if len(chunk) == 0 || m.events == nil {
		return
	}
	if tds, ok := m.events.(TerminalDataSink); ok {
		tds.EmitTerminalData(sessionID, chunk)
		return
	}
	m.events.Emit("terminal:data", map[string]string{
		"sessionId": sessionID,
		"data":      base64.StdEncoding.EncodeToString(chunk),
	})
}

func (m *Manager) emitTransfer(p models.TransferProgress) {
	m.emit("sftp:progress", p)
}

func (m *Manager) TestConnection(ctx context.Context, req models.ServerSaveRequest) (string, error) {
	cfg := &models.ServerConfig{
		ID:             req.ID,
		Name:           req.Name,
		Host:           strings.TrimSpace(req.Host),
		Port:           defaultPort(req.Port),
		Username:       strings.TrimSpace(req.Username),
		AuthType:       req.AuthType,
		Password:       req.Password,
		SSHKeyID:       req.SSHKeyID,
		TimeoutSeconds: req.TimeoutSeconds,
		Proxy: models.ProxyConfig{
			Type:     req.Proxy.Type,
			Host:     strings.TrimSpace(req.Proxy.Host),
			Port:     req.Proxy.Port,
			Username: strings.TrimSpace(req.Proxy.Username),
			Password: req.Proxy.Password,
		},
		JumpHost: models.JumpHostConfig{
			Mode:         req.JumpHost.Mode,
			ServerID:     req.JumpHost.ServerID,
			Host:         strings.TrimSpace(req.JumpHost.Host),
			Port:         req.JumpHost.Port,
			Username:     strings.TrimSpace(req.JumpHost.Username),
			AuthType:     req.JumpHost.AuthType,
			Password:     req.JumpHost.Password,
			SSHKeyID:     req.JumpHost.SSHKeyID,
			UseMainProxy: req.JumpHost.UseMainProxy,
		},
	}

	if req.ID != "" && m.store != nil {
		if existing, err := m.store.GetServerInternal(req.ID); err == nil {
			if req.KeepExistingPassword && cfg.Password == "" {
				cfg.Password = existing.Password
			}
			if req.Proxy.KeepExistingPassword && cfg.Proxy.Password == "" {
				cfg.Proxy.Password = existing.Proxy.Password
			}
			if req.JumpHost.KeepExistingPassword && cfg.JumpHost.Password == "" {
				cfg.JumpHost.Password = existing.JumpHost.Password
			}
		}
	}

	if cfg.Host == "" {
		return "", errors.New("请输入服务器 IP 或域名")
	}
	if cfg.TimeoutSeconds <= 0 {
		cfg.TimeoutSeconds = 12
	}

	start := time.Now()
	res, err := DialServer(ctx, cfg, m.store)
	cfg.Password = ""
	cfg.Proxy.Password = ""
	cfg.JumpHost.Password = ""
	if err != nil {
		return "", err
	}
	defer res.Close()

	elapsed := time.Since(start).Round(time.Millisecond)
	return fmt.Sprintf("已连通 %s", elapsed), nil
}

func (m *Manager) Connect(ctx context.Context, serverID string, cols, rows int) (models.SessionInfo, error) {
	srv, err := m.store.GetServerInternal(serverID)
	if err != nil {
		return models.SessionInfo{}, err
	}
	if cols <= 0 {
		cols = 80
	}
	if rows <= 0 {
		rows = 24
	}

	sessionID := uuid.NewString()
	dialCtx, cancelDial := context.WithCancel(ctx)
	sess := &sessionState{
		info: models.SessionInfo{
			SessionID:  sessionID,
			ServerID:   srv.ID,
			ServerName: srv.Name,
			Host:       srv.Host,
			Port:       defaultPort(srv.Port),
			Username:   srv.Username,
			Status:     "connecting",
			CreatedAt:  time.Now(),
		},
		cancelDial: cancelDial,
		stopCh:     make(chan struct{}),
		lastCols:   cols,
		lastRows:   rows,
		dirCache:   make(map[string]dirCacheEntry),
	}

	sess.recorder = NewCommandRecorder(func(cmd string) {
		m.updateCWDFromCommand(sess, cmd)
		rec, recErr := m.store.RecordCommand(srv.ID, srv.Name, sessionID, cmd)
		if recErr == nil && rec != nil {
			m.emit("command:recorded", rec)
		}
	})

	infoSnap := sess.info
	m.mu.Lock()
	m.sessions[sessionID] = sess
	m.mu.Unlock()
	m.emitSessionStatus(sess, infoSnap, false, nil)

	go m.establishSession(dialCtx, sess, srv, cols, rows)
	return infoSnap, nil
}
