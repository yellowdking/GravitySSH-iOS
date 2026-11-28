package sshclient

import (
	"context"
	"encoding/base64"
	"errors"
	"io"
	"sync/atomic"
	"time"

	"golang.org/x/crypto/ssh"
)

const maxKeepAliveFailures = 3

var (
	keepAliveProbeTimeout = 10 * time.Second
	wakeProbeTimeout      = 2500 * time.Millisecond
	errProbeInFlight      = errors.New("keepalive probe already in flight")
	pumpBatchWindow       = 6 * time.Millisecond
	pumpBatchMaxBytes     = 64 * 1024
	pumpReadBufSize       = 32 * 1024
)

// SetSuspended toggles XNU background suspension awareness on Manager.
// While suspended == true, keepAliveLoop pauses probe dispatches and ignores
// in-flight timeout failures so kernel timer freezes never kill live SSH sessions.
// When SetSuspended(false) is called, an immediate async keepalive@openssh.com
// probe is fired on every active connected session.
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
		go m.probeOnResume(sess, seq)
	}
}

// IsSuspended reports whether the manager is currently marked suspended.
func (m *Manager) IsSuspended() bool {
	if m == nil {
		return false
	}
	return m.suspended.Load()
}

func (m *Manager) probeOnResume(sess *sessionState, seq uint64) {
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

	err := sendKeepAliveProbe(client, stopCh, wakeProbeTimeout, &sess.keepAliveInFlight)
	if err == nil || errors.Is(err, context.Canceled) || errors.Is(err, errProbeInFlight) {
		return
	}
	if m.suspended.Load() || m.resumeSeq.Load() != seq {
		return
	}
	// Perform one quick confirmation probe before marking the session dead so transient
	// cellular/Wi-Fi handoff jitter does not drop a recoverable socket prematurely.
	err2 := sendKeepAliveProbe(client, stopCh, wakeProbeTimeout, &sess.keepAliveInFlight)
	if err2 == nil || errors.Is(err2, context.Canceled) || errors.Is(err2, errProbeInFlight) {
		return
	}
	if m.suspended.Load() || m.resumeSeq.Load() != seq {
		return
	}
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
		m.emit("terminal:data", map[string]string{
			"sessionId": sessionID,
			"data":      base64.StdEncoding.EncodeToString(pending),
		})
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
			if len(pending) == 0 && len(chunkCh) == 0 && (lastFlush.IsZero() || time.Since(lastFlush) >= pumpBatchWindow) {
				m.emit("terminal:data", map[string]string{
					"sessionId": sessionID,
					"data":      base64.StdEncoding.EncodeToString(chunk),
				})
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
					timer = time.NewTimer(pumpBatchWindow)
				} else {
					timer.Reset(pumpBatchWindow)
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
	m.emit("terminal:data", map[string]string{
		"sessionId": sessionID,
		"data":      base64.StdEncoding.EncodeToString([]byte(text)),
	})
}

func sendKeepAliveProbe(client *ssh.Client, stopCh <-chan struct{}, timeout time.Duration, inFlight *atomic.Bool) error {
	select {
	case <-stopCh:
		return context.Canceled
	default:
	}
	if inFlight != nil && !inFlight.CompareAndSwap(false, true) {
		return errProbeInFlight
	}
	errCh := make(chan error, 1)
	go func() {
		if inFlight != nil {
			defer inFlight.Store(false)
		}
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
			err := sendKeepAliveProbe(client, stopCh, keepAliveProbeTimeout, &sess.keepAliveInFlight)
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
