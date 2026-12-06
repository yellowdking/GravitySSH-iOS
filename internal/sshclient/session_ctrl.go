package sshclient

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"sync"
	"time"
	"unicode/utf8"
)

const writeChunkSize = 4096

// nextWriteChunkEnd computes a safe chunk end offset in (offset, len(raw)] that
// never splits a multi-byte UTF-8 rune or an in-progress ANSI/CSI/OSC escape sequence.
func nextWriteChunkEnd(raw []byte, offset, maxChunk int) int {
	n := len(raw)
	if offset >= n {
		return n
	}
	if maxChunk <= 0 {
		maxChunk = writeChunkSize
	}
	rem := n - offset
	if rem <= maxChunk {
		return n
	}
	if rem <= maxChunk+16 && (bytes.HasSuffix(raw[offset:], []byte("\x1b[201~")) ||
		bytes.HasSuffix(raw[offset:], []byte("\x9b201~")) ||
		bytes.HasSuffix(raw[offset:], []byte("\xc2\x9b201~"))) {
		return n
	}

	end := offset + maxChunk

	utf8End := end
	for utf8End > offset && !utf8.RuneStart(raw[utf8End]) {
		utf8End--
	}
	if utf8End > offset {
		end = utf8End
	}

	window := 16
	if end-offset < window {
		window = end - offset
	}
	scanStart := end - window
	for i := end - 1; i > offset && i >= scanStart; i-- {
		if raw[i] == 0x1b {
			if isIncompleteEscape(raw[i:end]) {
				return i
			}
			break
		}
		if raw[i] == 0x9b {
			if i-1 > offset && raw[i-1] == 0xc2 {
				if isIncompleteCSIParams(raw[i+1 : end]) {
					return i - 1
				}
				break
			}
			if raw[i-1] < 0x80 {
				if isIncompleteCSIParams(raw[i+1 : end]) {
					return i
				}
				break
			}
		}
	}
	return end
}

func isIncompleteCSIParams(params []byte) bool {
	for _, b := range params {
		if b >= 0x40 && b <= 0x7e {
			return false
		}
		if b < 0x20 || b > 0x3f {
			return false
		}
	}
	return true
}

func isIncompleteEscape(seq []byte) bool {
	if len(seq) <= 1 {
		return true
	}
	b1 := seq[1]
	switch {
	case b1 == '[':
		return isIncompleteCSIParams(seq[2:])
	case b1 == 'O' || b1 == '(' || b1 == ')' || b1 == '*' || b1 == '+':
		return len(seq) < 3
	case b1 >= 0x20 && b1 <= 0x2f:
		for _, b := range seq[2:] {
			if b >= 0x30 && b <= 0x7e {
				return false
			}
			if b < 0x20 || b > 0x2f {
				return false
			}
		}
		return true
	case b1 == ']' || b1 == 'P' || b1 == 'X' || b1 == '^' || b1 == '_':
		for j := 2; j < len(seq); j++ {
			if seq[j] == 0x07 || seq[j] == 0x9c {
				return false
			}
			if j+1 < len(seq) && seq[j] == 0xc2 && seq[j+1] == 0x9c {
				return false
			}
		}
		return true
	default:
		return false
	}
}

func (m *Manager) WriteInput(sessionID, data string) error {
	return m.WriteInputBytes(sessionID, []byte(data))
}

func (m *Manager) WriteInputBytes(sessionID string, raw []byte) error {
	sess := m.getSession(sessionID)
	if sess == nil {
		return fmt.Errorf("会话不存在: %s", sessionID)
	}
	sess.mu.Lock()
	stdin := sess.stdin
	rec := sess.recorder
	stopCh := sess.stopCh
	sess.mu.Unlock()
	if stdin == nil {
		return errors.New("终端尚未就绪")
	}
	var emitted []string
	sess.writeMu.Lock()
	for offset := 0; offset < len(raw); {
		select {
		case <-stopCh:
			sess.writeMu.Unlock()
			return errors.New("会话已断开")
		default:
		}
		end := nextWriteChunkEnd(raw, offset, writeChunkSize)
		if _, err := stdin.Write(raw[offset:end]); err != nil {
			sess.writeMu.Unlock()
			return err
		}
		offset = end
		if offset < len(raw) {
			timer := time.NewTimer(5 * time.Millisecond)
			select {
			case <-stopCh:
				timer.Stop()
				sess.writeMu.Unlock()
				return errors.New("会话已断开")
			case <-timer.C:
			}
		}
	}
	if rec != nil {
		emitted = rec.FeedInput(raw)
	}
	sess.writeMu.Unlock()

	if rec != nil && len(emitted) > 0 {
		rec.DispatchCommands(emitted)
	}
	return nil
}

// SessionStopCh returns the session's cancellation channel, or nil if unknown.
func (m *Manager) SessionStopCh(sessionID string) <-chan struct{} {
	if sess := m.getSession(sessionID); sess != nil {
		sess.mu.Lock()
		ch := sess.stopCh
		sess.mu.Unlock()
		return ch
	}
	return nil
}

// sessionExecContext creates a context bounded by timeout (if > 0) that cancels
// immediately when the SSH session's stopCh closes, without leaking watcher goroutines.
func (m *Manager) sessionExecContext(sessionID string, timeout time.Duration) (context.Context, context.CancelFunc) {
	var (
		ctx    context.Context
		cancel context.CancelFunc
	)
	if timeout > 0 {
		ctx, cancel = context.WithTimeout(context.Background(), timeout)
	} else {
		ctx, cancel = context.WithCancel(context.Background())
	}
	stopCh := m.SessionStopCh(sessionID)
	if stopCh == nil {
		return ctx, cancel
	}
	select {
	case <-stopCh:
		cancel()
		return ctx, cancel
	default:
	}
	done := make(chan struct{})
	var once sync.Once
	go func() {
		select {
		case <-stopCh:
			cancel()
		case <-ctx.Done():
		case <-done:
		}
	}()
	return ctx, func() {
		once.Do(func() {
			close(done)
			cancel()
		})
	}
}

// Resize records the latest terminal dimensions even while connecting,
// and forwards WindowChange to the live SSH session once ready.
func (m *Manager) Resize(sessionID string, cols, rows int) error {
	if cols <= 0 || rows <= 0 {
		return nil
	}
	sess := m.getSession(sessionID)
	if sess == nil {
		return nil
	}
	sess.mu.Lock()
	sess.lastCols = cols
	sess.lastRows = rows
	sshSess := sess.sshSession
	sess.mu.Unlock()
	if sshSess == nil {
		return nil
	}
	return sshSess.WindowChange(rows, cols)
}

func (m *Manager) Disconnect(sessionID string) {
	m.mu.Lock()
	sess, ok := m.sessions[sessionID]
	if ok {
		delete(m.sessions, sessionID)
	}
	m.mu.Unlock()
	if ok {
		sess.mu.Lock()
		sess.userClosed = true
		cancelDial := sess.cancelDial
		sess.cancelDial = nil
		sess.mu.Unlock()
		if cancelDial != nil {
			cancelDial()
		}
		m.markDisconnected(sess, "已主动断开连接")
		sess.bgWg.Wait()
	}
}

func (m *Manager) CloseAll() {
	m.mu.Lock()
	all := make([]*sessionState, 0, len(m.sessions))
	for id, s := range m.sessions {
		all = append(all, s)
		delete(m.sessions, id)
	}
	m.mu.Unlock()
	for _, s := range all {
		s.mu.Lock()
		s.userClosed = true
		cancelDial := s.cancelDial
		s.cancelDial = nil
		s.mu.Unlock()
		if cancelDial != nil {
			cancelDial()
		}
		m.markDisconnected(s, "应用关闭")
	}
	for _, s := range all {
		s.bgWg.Wait()
	}
}
