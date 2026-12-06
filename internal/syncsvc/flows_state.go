package syncsvc

import (
	"context"
	"errors"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/synctool/sdk/go/client"
	synccrypto "github.com/yellowdking/synctool/sdk/go/crypto"
	"github.com/yellowdking/synctool/sdk/go/envelope"
)

type offerReadyOutcome struct {
	info client.OfferReadyInfo
	err  error
}

type flowSession struct {
	mu           sync.Mutex
	sessionID    string
	status       models.SyncFlowStatus
	createdAt    time.Time
	cancel       context.CancelFunc
	sasInputCh   chan string
	sasConfirmCh chan bool
	offerOnce    sync.Once
	offerCh      chan offerReadyOutcome
}

func (f *flowSession) snapshot() models.SyncFlowStatus {
	f.mu.Lock()
	defer f.mu.Unlock()
	cp := f.status
	if f.status.PairedDevice != nil {
		pd := *f.status.PairedDevice
		cp.PairedDevice = &pd
	}
	if f.status.Preview != nil {
		pv := *f.status.Preview
		cp.Preview = &pv
	}
	return cp
}

func isTerminalFlowState(st string) bool {
	switch st {
	case "ready_preview", "completed", "error", "cancelled":
		return true
	default:
		return false
	}
}

func (m *Manager) registerFlow(purpose, role string, mode int, cancel context.CancelFunc) *flowSession {
	id := uuid.NewString()
	sess := &flowSession{
		sessionID: id,
		status: models.SyncFlowStatus{
			SessionID: id,
			Purpose:   purpose,
			Role:      role,
			Mode:      mode,
			State:     "waiting_peer",
		},
		createdAt:    time.Now(),
		cancel:       cancel,
		sasInputCh:   make(chan string, 1),
		sasConfirmCh: make(chan bool, 1),
		offerCh:      make(chan offerReadyOutcome, 1),
	}

	var evictedPreviewIDs []string
	m.flowMu.Lock()
	for len(m.flows) >= maxTrackedFlows {
		var oldestID string
		var oldestAt time.Time
		for k, v := range m.flows {
			v.mu.Lock()
			term := isTerminalFlowState(v.status.State)
			at := v.createdAt
			v.mu.Unlock()
			if term && (oldestID == "" || at.Before(oldestAt)) {
				oldestID = k
				oldestAt = at
			}
		}
		if oldestID == "" {
			for k, v := range m.flows {
				if oldestID == "" || v.createdAt.Before(oldestAt) {
					oldestID = k
					oldestAt = v.createdAt
				}
			}
		}
		if oldestID == "" {
			break
		}
		if victim := m.flows[oldestID]; victim != nil {
			if victim.cancel != nil {
				victim.cancel()
			}
			victim.mu.Lock()
			if victim.status.Preview != nil && victim.status.Preview.PreviewID != "" {
				evictedPreviewIDs = append(evictedPreviewIDs, victim.status.Preview.PreviewID)
				victim.status.Preview = nil
			}
			if victim.status.State == "ready_preview" {
				victim.status.State = "cancelled"
				victim.status.Message = "同步操作已取消"
			}
			victim.mu.Unlock()
		}
		delete(m.flows, oldestID)
	}
	m.flows[id] = sess
	m.flowMu.Unlock()
	for _, pid := range evictedPreviewIDs {
		m.clearPreview(pid)
	}
	return sess
}

func (m *Manager) getFlow(sessionID string) (*flowSession, bool) {
	m.flowMu.Lock()
	sess, ok := m.flows[strings.TrimSpace(sessionID)]
	m.flowMu.Unlock()
	return sess, ok
}

func (m *Manager) updateFlow(sess *flowSession, mut func(st *models.SyncFlowStatus) bool) {
	sess.mu.Lock()
	emit := mut(&sess.status)
	snap := sess.status
	if sess.status.PairedDevice != nil {
		pd := *sess.status.PairedDevice
		snap.PairedDevice = &pd
	}
	if sess.status.Preview != nil {
		pv := *sess.status.Preview
		snap.Preview = &pv
	}
	sess.mu.Unlock()

	if emit {
		m.emitEvent("sync:flow_status", snap)
	}
}

func (m *Manager) finishFlowWithError(sess *flowSession, flowCtx context.Context, err error) {
	sess.offerOnce.Do(func() {
		sess.offerCh <- offerReadyOutcome{err: err}
	})
	m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
		if st.State == "cancelled" {
			return false
		}
		if flowCtx.Err() != nil || envelope.IsCode(err, envelope.ErrCodeCancelled) {
			st.State = "cancelled"
			if st.Message == "" {
				st.Message = "同步操作已取消"
			}
			return true
		}
		st.State = "error"
		st.Message = FormatSyncError(err).Error()
		return true
	})
}

func (m *Manager) cancelAllFlows(reason string) {
	m.flowMu.Lock()
	list := make([]*flowSession, 0, len(m.flows))
	for _, s := range m.flows {
		list = append(list, s)
	}
	clear(m.flows)
	m.flowMu.Unlock()

	for _, s := range list {
		if s.cancel != nil {
			s.cancel()
		}
		var previewID string
		m.updateFlow(s, func(st *models.SyncFlowStatus) bool {
			if st.Preview != nil && st.Preview.PreviewID != "" {
				previewID = st.Preview.PreviewID
				st.Preview = nil
			}
			if st.State == "ready_preview" {
				st.State = "cancelled"
				st.Message = reason
				return true
			}
			if isTerminalFlowState(st.State) {
				return false
			}
			st.State = "cancelled"
			st.Message = reason
			return true
		})
		if previewID != "" {
			m.clearPreview(previewID)
		}
	}
}

func (m *Manager) makeInitiatorSASCallback(sess *flowSession, flowCtx context.Context) func() (string, error) {
	calls := 0
	return func() (string, error) {
		calls++
		rem := max(1, 4-calls)
		m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
			st.State = "awaiting_sas_input"
			st.SASAttemptsRemaining = rem
			if calls > 1 {
				st.Message = "安全码不匹配，请重新输入"
			} else {
				st.Message = ""
			}
			return true
		})
		select {
		case code := <-sess.sasInputCh:
			m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
				st.State = "transferring"
				st.Message = ""
				return true
			})
			return code, nil
		case <-flowCtx.Done():
			return "", flowCtx.Err()
		}
	}
}

func (m *Manager) makeResponderSASConfirmCallback(sess *flowSession, flowCtx context.Context) func(string) error {
	return func(sas6 string) error {
		m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
			st.Mode = synccrypto.ModeCommitSAS
			st.State = "awaiting_sas_confirm"
			st.SAS = sas6
			st.Message = "请与发送端核对 6 位安全码是否完全一致"
			return true
		})
		select {
		case approved := <-sess.sasConfirmCh:
			if !approved {
				return errors.New("已拒绝安全码核验")
			}
			m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
				st.State = "transferring"
				st.Message = ""
				return true
			})
			return nil
		case <-flowCtx.Done():
			return flowCtx.Err()
		}
	}
}

func (m *Manager) makeProgressCallback(sess *flowSession) func(envelope.TransferEvent) {
	return func(ev envelope.TransferEvent) {
		m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
			if isTerminalFlowState(st.State) {
				return false
			}
			changed := st.State != "transferring"
			st.State = "transferring"
			st.BytesDone = ev.BytesDone
			st.BytesTotal = ev.BytesTotal
			return changed || ev.BytesDone == ev.BytesTotal
		})
	}
}

func (m *Manager) makeOfferReadyCallback(sess *flowSession) func(client.OfferReadyInfo) {
	return func(info client.OfferReadyInfo) {
		expStr := formatUnixRFC3339(info.ExpiresAt)
		m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
			st.State = "waiting_peer"
			st.PairURI = info.PairURI
			st.RoomCode = info.DisplayCode
			st.ExpiresAt = expStr
			return true
		})
		sess.offerOnce.Do(func() {
			sess.offerCh <- offerReadyOutcome{info: info}
		})
	}
}

func (m *Manager) waitOfferReady(ctx context.Context, sess *flowSession) (client.OfferReadyInfo, error) {
	waitCtx, cancel := context.WithTimeout(ctx, defaultOfferWaitMax)
	defer cancel()
	select {
	case out := <-sess.offerCh:
		if out.err != nil {
			if sess.cancel != nil {
				sess.cancel()
			}
			return client.OfferReadyInfo{}, FormatSyncError(out.err)
		}
		return out.info, nil
	case <-waitCtx.Done():
		if sess.cancel != nil {
			sess.cancel()
		}
		return client.OfferReadyInfo{}, errors.New("创建中继同步房间超时，请检查网络连接")
	}
}


// GetFlowStatus returns a snapshot of the specified interactive sync flow session.
func (m *Manager) GetFlowStatus(sessionID string) (models.SyncFlowStatus, error) {
	sess, ok := m.getFlow(sessionID)
	if !ok {
		return models.SyncFlowStatus{}, errors.New("同步会话不存在或已过期")
	}
	return sess.snapshot(), nil
}

// SubmitSASInput feeds the 6-digit SAS entered by the Initiator into the waiting m=2 handshake.
func (m *Manager) SubmitSASInput(sessionID, sasCode string) error {
	sess, ok := m.getFlow(sessionID)
	if !ok {
		return errors.New("同步会话不存在或已过期")
	}
	st := sess.snapshot()
	if st.State != "awaiting_sas_input" {
		return errors.New("当前同步会话不在等待输入安全核验码状态")
	}
	clean := strings.TrimSpace(sasCode)
	if clean == "" {
		return errors.New("请输入 6 位安全核验码")
	}
	select {
	case sess.sasInputCh <- clean:
		return nil
	default:
		return errors.New("安全核验码正在提交处理中，请稍候")
	}
}

// ConfirmSAS feeds the Responder's mandatory SAS visual verification decision into OnSASConfirm.
func (m *Manager) ConfirmSAS(sessionID string, approved bool) error {
	sess, ok := m.getFlow(sessionID)
	if !ok {
		return errors.New("同步会话不存在或已过期")
	}
	st := sess.snapshot()
	if st.State != "awaiting_sas_confirm" {
		return errors.New("当前同步会话不在等待确认安全核验码状态")
	}
	select {
	case sess.sasConfirmCh <- approved:
		return nil
	default:
		return errors.New("安全核验确认已提交")
	}
}

// CancelFlow aborts an active interactive sync flow and closes/burns its relay room.
func (m *Manager) CancelFlow(sessionID string) error {
	sess, ok := m.getFlow(sessionID)
	if !ok {
		return nil
	}
	if sess.cancel != nil {
		sess.cancel()
	}
	var previewID string
	m.updateFlow(sess, func(st *models.SyncFlowStatus) bool {
		if st.Preview != nil && st.Preview.PreviewID != "" {
			previewID = st.Preview.PreviewID
			st.Preview = nil
		}
		if st.State == "ready_preview" {
			st.State = "cancelled"
			st.Message = "同步操作已取消"
			return true
		}
		if isTerminalFlowState(st.State) {
			return false
		}
		st.State = "cancelled"
		st.Message = "同步操作已取消"
		return true
	})
	if previewID != "" {
		m.clearPreview(previewID)
	}
	return nil
}
