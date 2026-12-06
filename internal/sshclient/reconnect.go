package sshclient

import (
	"context"
	"errors"
	"io"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/crypto/ssh"
)

const maxKeepAliveFailures = 3

var (
	probeTimeoutMu        sync.RWMutex
	keepAliveProbeTimeout = 10 * time.Second
	wakeProbeTimeout      = 2500 * time.Millisecond
	errProbeInFlight      = errors.New("keepalive probe already in flight")
	pumpBatchWindow       = 6 * time.Millisecond
	pumpBatchMaxBytes     = 64 * 1024
	pumpReadBufSize       = 32 * 1024
)

func getKeepAliveProbeTimeout() time.Duration {
	probeTimeoutMu.RLock()
	defer probeTimeoutMu.RUnlock()
	return keepAliveProbeTimeout
}

func getWakeProbeTimeout() time.Duration {
	probeTimeoutMu.RLock()
	defer probeTimeoutMu.RUnlock()
	return wakeProbeTimeout
}

func getPumpBatchWindow() time.Duration {
	probeTimeoutMu.RLock()
	defer probeTimeoutMu.RUnlock()
	return pumpBatchWindow
}

func setPumpBatchWindow(d time.Duration) time.Duration {
	probeTimeoutMu.Lock()
	prev := pumpBatchWindow
	pumpBatchWindow = d
	probeTimeoutMu.Unlock()
	return prev
}

func (m *Manager) SetSuspended(suspended bool) {
	if m == nil {
		return
	}
	if suspended {
		m.suspended.Store(true)
		m.resumeSeq.Add(1)
		return
	}

	m.suspended.Store(false)
	seq := m.resumeSeq.Add(1)

	m.mu.RLock()
	active := make([]*sessionState, 0, len(m.sessions))
	for _, s := range m.sessions {
		active = append(active, s)
	}
	m.mu.RUnlock()

	for _, sess := range active {
		sess.mu.Lock()
		canProbe := !sess.closed && !sess.userClosed
		if canProbe {
			sess.bgWg.Add(1)
		}
		sess.mu.Unlock()
		if canProbe {
			go func(s *sessionState) {
				defer s.bgWg.Done()
				m.probeOnResume(s, seq)
			}(sess)
		}
	}
}

func (m *Manager) IsSuspended() bool {
	if m == nil {
		return false
	}
	return m.suspended.Load()
}

func waitInFlightKeepAliveClear(sess *sessionState, stopCh <-chan struct{}, maxWait time.Duration) bool {
	if !sess.keepAliveInFlight.Load() {
		return true
	}
	deadline := time.Now().Add(maxWait)
	ticker := time.NewTicker(15 * time.Millisecond)
	defer ticker.Stop()
	for {
		if !sess.keepAliveInFlight.Load() {
			return true
		}
		if !time.Now().Before(deadline) {
			return !sess.keepAliveInFlight.Load()
		}
		select {
		case <-stopCh:
			return true
		case <-ticker.C:
		}
	}
}

func (m *Manager) probeOnResume(sess *sessionState, seq uint64) {
	wakeTimeout := getWakeProbeTimeout()
	sess.mu.Lock()
	var client *ssh.Client
	if sess.dialRes != nil {
		client = sess.dialRes.Client
	}
	stopCh := sess.stopCh
	closed := sess.closed || sess.userClosed
	sess.mu.Unlock()
	if closed || client == nil || m.suspended.Load() {
		return
	}

	err := sendKeepAliveProbeWithStart(client, stopCh, wakeTimeout, &sess.keepAliveInFlight, &sess.keepAliveStartedAt)
	if err == nil || errors.Is(err, context.Canceled) {
		return
	}
	if m.suspended.Load() || m.resumeSeq.Load() != seq {
		return
	}

	if errors.Is(err, errProbeInFlight) {
		startedNano := sess.keepAliveStartedAt.Load()
		if startedNano > 0 && time.Since(time.Unix(0, startedNano)) >= wakeTimeout {
			// Pre-suspend probe has already hung past wakeProbeTimeout on a dead socket; force-close & disconnect.
			_ = client.Close()
			m.markDisconnected(sess, "连接心跳超时，会话已断开")
			return
		}
		rem := wakeTimeout
		if startedNano > 0 {
			if elapsed := time.Since(time.Unix(0, startedNano)); elapsed > 0 && elapsed < wakeTimeout {
				rem = wakeTimeout - elapsed
			}
		}
		if !waitInFlightKeepAliveClear(sess, stopCh, rem) {
			if m.suspended.Load() || m.resumeSeq.Load() != seq {
				return
			}
			_ = client.Close()
			m.markDisconnected(sess, "连接心跳超时，会话已断开")
			return
		}
		if m.suspended.Load() || m.resumeSeq.Load() != seq {
			return
		}
	} else if sess.keepAliveInFlight.Load() {
		// Our first wake probe timed out and is still blocked in SendRequest; give it one confirmation window.
		if !waitInFlightKeepAliveClear(sess, stopCh, wakeTimeout) {
			if m.suspended.Load() || m.resumeSeq.Load() != seq {
				return
			}
			_ = client.Close()
			m.markDisconnected(sess, "连接心跳超时，会话已断开")
			return
		}
		if m.suspended.Load() || m.resumeSeq.Load() != seq {
			return
		}
	}

	err2 := sendKeepAliveProbeWithStart(client, stopCh, wakeTimeout, &sess.keepAliveInFlight, &sess.keepAliveStartedAt)
	if err2 == nil || errors.Is(err2, context.Canceled) {
		return
	}
	if m.suspended.Load() || m.resumeSeq.Load() != seq {
		return
	}
	_ = client.Close()
	m.markDisconnected(sess, "连接心跳超时，会话已断开")
}

func (m *Manager) pumpOutput(sessionID string, r io.Reader, rec *CommandRecorder) {
	chunkCh := make(chan []byte, 8)
	go func() {
		defer close(chunkCh)
		buf := make([]byte, pumpReadBufSize)
		for {
			n, err := r.Read(buf)
			if n > 0 {
				cp := make([]byte, n)
				copy(cp, buf[:n])
				chunkCh <- cp
			}
			if err != nil {
				return
			}
		}
	}()

	var (
		pending   []byte
		lastFlush time.Time
		timer     *time.Timer
		timerC    <-chan time.Time
	)
	stopTimer := func() {
		if timer != nil {
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			timerC = nil
		}
	}
	flush := func() {
		stopTimer()
		if len(pending) == 0 {
			return
		}
		m.emitTerminalData(sessionID, pending)
		if cap(pending) > pumpBatchMaxBytes*2 {
			pending = nil
		} else {
			pending = pending[:0]
		}
		lastFlush = time.Now()
	}
	defer stopTimer()

	for {
		select {
		case chunk, ok := <-chunkCh:
			if !ok {
				flush()
				return
			}
			if rec != nil {
				rec.FeedOutput(chunk)
			}
			batchWin := getPumpBatchWindow()
			if len(pending) == 0 && len(chunkCh) == 0 && (lastFlush.IsZero() || time.Since(lastFlush) >= batchWin) {
				m.emitTerminalData(sessionID, chunk)
				lastFlush = time.Now()
				continue
			}
			pending = append(pending, chunk...)
			if len(pending) >= pumpBatchMaxBytes {
				flush()
				continue
			}
			if timerC == nil {
				if timer == nil {
					timer = time.NewTimer(batchWin)
				} else {
					timer.Reset(batchWin)
				}
				timerC = timer.C
			}
		case <-timerC:
			timerC = nil
			flush()
		}
	}
}

func (m *Manager) sendTerminalText(sessionID, text string) {
	m.emitTerminalData(sessionID, []byte(text))
}

func sendKeepAliveProbe(client *ssh.Client, stopCh <-chan struct{}, timeout time.Duration, inFlight *atomic.Bool) error {
	return sendKeepAliveProbeWithStart(client, stopCh, timeout, inFlight, nil)
}

func sendKeepAliveProbeWithStart(
	client *ssh.Client,
	stopCh <-chan struct{},
	timeout time.Duration,
	inFlight *atomic.Bool,
	startedAt *atomic.Int64,
) error {
	select {
	case <-stopCh:
		return context.Canceled
	default:
	}
	if inFlight != nil && !inFlight.CompareAndSwap(false, true) {
		return errProbeInFlight
	}
	if startedAt != nil {
		startedAt.Store(time.Now().UnixNano())
	}
	errCh := make(chan error, 1)
	go func() {
		defer func() {
			if startedAt != nil {
				startedAt.Store(0)
			}
			if inFlight != nil {
				inFlight.Store(false)
			}
		}()
		_, _, err := client.SendRequest("keepalive@openssh.com", true, nil)
		errCh <- err
	}()
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-stopCh:
		return context.Canceled
	case err := <-errCh:
		return err
	case <-timer.C:
		return errors.New("keepalive probe timed out")
	}
}

func (m *Manager) keepAliveLoop(sess *sessionState, stopCh chan struct{}, interval time.Duration) {
	if interval <= 0 {
		return
	}
	timer := time.NewTimer(interval)
	defer timer.Stop()

	failures := 0
	for {
		select {
		case <-stopCh:
			return
		case <-timer.C:
			if m.suspended.Load() {
				failures = 0
				timer.Reset(interval)
				continue
			}
			sess.mu.Lock()
			var client *ssh.Client
			if sess.dialRes != nil {
				client = sess.dialRes.Client
			}
			closed := sess.closed || sess.userClosed
			sess.mu.Unlock()
			if closed || client == nil {
				return
			}
			seq := m.resumeSeq.Load()
			err := sendKeepAliveProbeWithStart(client, stopCh, getKeepAliveProbeTimeout(), &sess.keepAliveInFlight, &sess.keepAliveStartedAt)
			if errors.Is(err, context.Canceled) {
				return
			}
			if m.suspended.Load() || m.resumeSeq.Load() != seq {
				failures = 0
				timer.Reset(interval)
				continue
			}
			if err != nil {
				failures++
				if failures >= maxKeepAliveFailures {
					_ = client.Close()
					m.markDisconnected(sess, "连接心跳超时，会话已断开")
					return
				}
			} else {
				failures = 0
			}
			timer.Reset(interval)
		}
	}
}
