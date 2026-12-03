// Package jcodedriver integrates JCode as an equal backend over its native
// Unix domain socket NDJSON protocol, preserving continue_on_disconnect: true,
// live steering, permissions, models, and session management.
package jcodedriver

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"dev.ziran/adapter-v5/agentsdk"
)

type Config struct {
	SocketPath  string // default: $JCODE_SOCKET or ~/.jcode/jcode.sock
	SessionsDir string // default: ~/.jcode/sessions
	Binary      string // default: "jcode"
}

type cachedJCodeSession struct {
	mtimeNs int64
	size    int64
	sess    agentsdk.Session
}

type Driver struct {
	cfg    Config
	nextID atomic.Uint64
	mu     sync.Mutex
	// Keep active socket connections per session for cancel/permission/steering.
	conns map[string]net.Conn
	cache map[string]cachedJCodeSession
}

func resolveSocketPath(explicit, jcodeHome string) string {
	if explicit != "" {
		return explicit
	}
	if envSock := os.Getenv("JCODE_SOCKET"); envSock != "" {
		return envSock
	}
	var candidates []string
	if os.Getenv("JCODE_HOME") != "" && jcodeHome != "" {
		candidates = append(candidates, filepath.Join(jcodeHome, "jcode.sock"))
	}
	if xdg := os.Getenv("XDG_RUNTIME_DIR"); xdg != "" {
		candidates = append(candidates, filepath.Join(xdg, "jcode.sock"))
	}
	if tmp := os.TempDir(); tmp != "" {
		candidates = append(candidates, filepath.Join(tmp, "jcode.sock"))
	}
	if jcodeHome != "" {
		candidates = append(candidates, filepath.Join(jcodeHome, "jcode.sock"))
	}
	for _, c := range candidates {
		if _, err := os.Stat(c); err == nil {
			return c
		}
	}
	if len(candidates) > 0 {
		return candidates[0]
	}
	return ""
}

func New(cfg Config) *Driver {
	home, _ := os.UserHomeDir()
	jcodeHome := os.Getenv("JCODE_HOME")
	if jcodeHome == "" && home != "" {
		jcodeHome = filepath.Join(home, ".jcode")
	}
	cfg.SocketPath = resolveSocketPath(cfg.SocketPath, jcodeHome)
	if cfg.SessionsDir == "" && jcodeHome != "" {
		cfg.SessionsDir = filepath.Join(jcodeHome, "sessions")
	}
	if cfg.Binary == "" {
		cfg.Binary = "jcode"
	}
	return &Driver{
		cfg:   cfg,
		conns: make(map[string]net.Conn),
		cache: make(map[string]cachedJCodeSession),
	}
}

func (d *Driver) ID() string { return "jcode" }

func (d *Driver) Capabilities() agentsdk.Capabilities {
	return agentsdk.Capabilities{
		Streaming:       true,
		Steering:        true,
		Cancel:          true,
		Permissions:     true,
		Models:          true,
		ReasoningEffort: true,
		Plan:            true,
		Swarm:           true,
		HistoryIndex:    true,
		SessionsManage:  true,
	}
}

func (d *Driver) Info(ctx context.Context) (agentsdk.BackendInfo, error) {
	info := agentsdk.BackendInfo{
		ID:            d.ID(),
		Name:          "JCode",
		AgentProtocol: agentsdk.ProtocolVersion,
		Capabilities:  d.Capabilities(),
	}
	if bin, err := exec.LookPath(d.cfg.Binary); err == nil {
		if out, err := exec.CommandContext(ctx, bin, "--version").CombinedOutput(); err == nil {
			info.Version = strings.TrimSpace(string(out))
		}
	}
	conn, err := d.dialSocket(ctx)
	if err != nil {
		info.Healthy = false
		info.StatusMessage = "jcode daemon socket unreachable: " + err.Error()
		return info, nil
	}
	_ = conn.Close()
	info.Healthy = true
	return info, nil
}

func (d *Driver) dialSocket(ctx context.Context) (net.Conn, error) {
	sockPath := d.cfg.SocketPath
	if sockPath != "" {
		if _, err := os.Stat(sockPath); err != nil {
			home, _ := os.UserHomeDir()
			jcodeHome := os.Getenv("JCODE_HOME")
			if jcodeHome == "" && home != "" {
				jcodeHome = filepath.Join(home, ".jcode")
			}
			if resolved := resolveSocketPath("", jcodeHome); resolved != "" {
				sockPath = resolved
			}
		}
	}
	if sockPath == "" {
		return nil, fmt.Errorf("%w: jcode socket path not configured", agentsdk.ErrUnavailable)
	}
	dialer := net.Dialer{Timeout: 3 * time.Second}
	return dialer.DialContext(ctx, "unix", sockPath)
}

func writeNDJSON(conn net.Conn, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	_, err = conn.Write(append(b, '\n'))
	return err
}

// ListSessions reads JCode session files directly (fast for 200+ sessions) and
// falls back gracefully if the sessions dir doesn't exist yet.
func (d *Driver) ListSessions(_ context.Context) ([]agentsdk.Session, error) {
	if d.cfg.SessionsDir == "" {
		return []agentsdk.Session{}, nil
	}
	entries, err := os.ReadDir(d.cfg.SessionsDir)
	if err != nil {
		if os.IsNotExist(err) {
			return []agentsdk.Session{}, nil
		}
		return nil, err
	}
	out := make([]agentsdk.Session, 0, len(entries))
	for _, ent := range entries {
		if ent.IsDir() || !strings.HasSuffix(ent.Name(), ".json") {
			continue
		}
		path := filepath.Join(d.cfg.SessionsDir, ent.Name())
		fi, err := ent.Info()
		if err != nil {
			continue
		}
		sid := strings.TrimSuffix(ent.Name(), ".json")
		mtimeNs := fi.ModTime().UnixNano()
		sz := fi.Size()

		d.mu.Lock()
		cached, hit := d.cache[sid]
		d.mu.Unlock()
		if hit && cached.mtimeNs == mtimeNs && cached.size == sz {
			out = append(out, cached.sess)
			continue
		}

		title := sid
		status := "idle"
		workingDir := ""
		parentID := ""
		agentLabel := "jcode"
		msgCount := 0
		if b, err := os.ReadFile(path); err == nil {
			var doc struct {
				ID              string            `json:"id"`
				Title           string            `json:"title"`
				ShortName       string            `json:"short_name"`
				Status          string            `json:"status"`
				WorkingDir      string            `json:"working_dir"`
				ParentSessionID string            `json:"parent_session_id"`
				AgentLabel      string            `json:"agent_label"`
				Messages        []json.RawMessage `json:"messages"`
			}
			if json.Unmarshal(b, &doc) == nil {
				if doc.ID != "" {
					sid = doc.ID
				}
				if doc.Title != "" && !strings.HasPrefix(doc.Title, "session_") {
					title = doc.Title
				} else if firstPrompt := extractFirstUserPrompt(b); firstPrompt != "" {
					title = firstPrompt
				} else if doc.ShortName != "" {
					title = doc.ShortName
				}
				if doc.Status != "" {
					status = doc.Status
				}
				workingDir = doc.WorkingDir
				parentID = doc.ParentSessionID
				if doc.AgentLabel != "" {
					agentLabel = doc.AgentLabel
				}
				msgCount = len(doc.Messages)
			}
		}
		sess := agentsdk.Session{
			ID:              sid,
			BackendID:       d.ID(),
			Title:           title,
			Status:          status,
			WorkingDir:      workingDir,
			UpdatedAtMs:     fi.ModTime().UnixMilli(),
			MessageCount:    msgCount,
			TranscriptBytes: sz,
			ParentSessionID: parentID,
			AgentLabel:      agentLabel,
		}
		d.mu.Lock()
		d.cache[strings.TrimSuffix(ent.Name(), ".json")] = cachedJCodeSession{mtimeNs: mtimeNs, size: sz, sess: sess}
		d.mu.Unlock()
		out = append(out, sess)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].UpdatedAtMs > out[j].UpdatedAtMs })
	return out, nil
}

func (d *Driver) GetHistory(ctx context.Context, sessionID string, offset, limit int) (agentsdk.HistoryPage, error) {
	// Fast path: read persisted JCode session file if present.
	if d.cfg.SessionsDir != "" {
		path := filepath.Join(d.cfg.SessionsDir, sessionID+".json")
		if b, err := os.ReadFile(path); err == nil {
			if msgs, ok := parseJCodeSessionMessages(b); ok {
				return sliceHistory(msgs, offset, limit), nil
			}
		}
	}
	// Fallback: query daemon over Unix socket with continue_on_disconnect: true.
	conn, err := d.dialSocket(ctx)
	if err != nil {
		return agentsdk.HistoryPage{Messages: []agentsdk.Message{}}, nil
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	id := d.nextID.Add(1)
	if err := writeNDJSON(conn, map[string]any{
		"type":                   "subscribe",
		"id":                     id,
		"target_session_id":      sessionID,
		"continue_on_disconnect": true,
	}); err != nil {
		return agentsdk.HistoryPage{}, err
	}
	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	for sc.Scan() {
		var frame map[string]json.RawMessage
		if json.Unmarshal(sc.Bytes(), &frame) != nil {
			continue
		}
		var typ string
		_ = json.Unmarshal(frame["type"], &typ)
		if typ == "history" {
			if msgs, ok := parseJCodeSessionMessages(sc.Bytes()); ok {
				return sliceHistory(msgs, offset, limit), nil
			}
			break
		}
		if typ == "error" {
			break
		}
	}
	return agentsdk.HistoryPage{Messages: []agentsdk.Message{}}, nil
}

type jcodeContentBlock struct {
	Type      string          `json:"type"`
	Text      string          `json:"text"`
	ID        string          `json:"id"`
	Name      string          `json:"name"`
	Input     json.RawMessage `json:"input"`
	ToolUseID string          `json:"tool_use_id"`
	Content   json.RawMessage `json:"content"`
}

type jcodeToolCallMeta struct {
	Name  string
	Input string
}

func extractFirstUserPrompt(raw []byte) string {
	msgs, ok := parseJCodeSessionMessages(raw)
	if !ok {
		return ""
	}
	for _, m := range msgs {
		if m.Role != "user" {
			continue
		}
		for _, line := range strings.Split(m.Content, "\n") {
			trimmed := strings.TrimSpace(line)
			if trimmed == "" {
				continue
			}
			trimmed = strings.TrimLeft(trimmed, "# ")
			if trimmed == "" {
				continue
			}
			runes := []rune(trimmed)
			if len(runes) > 64 {
				return string(runes[:64]) + "…"
			}
			return trimmed
		}
	}
	return ""
}

func compactRawJSON(raw json.RawMessage) string {
	trimmed := strings.TrimSpace(string(raw))
	if trimmed == "" || trimmed == "null" {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	return trimmed
}

func extractBlockTextContent(raw json.RawMessage) string {
	trimmed := strings.TrimSpace(string(raw))
	if trimmed == "" || trimmed == "null" {
		return ""
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var blocks []jcodeContentBlock
	if json.Unmarshal(raw, &blocks) == nil {
		var sb strings.Builder
		for _, b := range blocks {
			if b.Text != "" {
				sb.WriteString(b.Text)
			}
		}
		return sb.String()
	}
	return trimmed
}

func parseJCodeTimestampMs(ts string) int64 {
	if ts == "" {
		return 0
	}
	if t, err := time.Parse(time.RFC3339Nano, ts); err == nil {
		return t.UnixMilli()
	}
	return 0
}

func isJCodeInternalNoise(text string) bool {
	trimmed := strings.TrimSpace(text)
	return strings.HasPrefix(trimmed, "<system-reminder>") ||
		strings.HasPrefix(trimmed, "[Attached image associated with the preceding tool result:")
}

func parseJCodeSessionMessages(raw []byte) ([]agentsdk.Message, bool) {
	var doc struct {
		Messages []struct {
			Role        string          `json:"role"`
			DisplayRole string          `json:"display_role"`
			Timestamp   string          `json:"timestamp"`
			Content     json.RawMessage `json:"content"`
			Reasoning   string          `json:"reasoning"`
			ToolName    string          `json:"tool_name"`
			ToolCallID  string          `json:"tool_call_id"`
			ToolInput   string          `json:"tool_input"`
			ToolData    *struct {
				ID    string          `json:"id"`
				Name  string          `json:"name"`
				Input json.RawMessage `json:"input"`
			} `json:"tool_data"`
		} `json:"messages"`
	}
	if json.Unmarshal(raw, &doc) != nil {
		return nil, false
	}

	toolMap := make(map[string]jcodeToolCallMeta)
	msgs := make([]agentsdk.Message, 0, len(doc.Messages))

	for _, m := range doc.Messages {
		tsMs := parseJCodeTimestampMs(m.Timestamp)
		effRole := m.Role
		if m.DisplayRole == "system" {
			effRole = "system"
		}

		// Case 1: content is already a plain string (socket HistoryMessage or legacy/test fixture).
		var plain string
		if json.Unmarshal(m.Content, &plain) == nil {
			if (effRole == "user" || effRole == "system") && isJCodeInternalNoise(plain) {
				continue
			}
			tName := m.ToolName
			tCallID := m.ToolCallID
			tInput := m.ToolInput
			if m.ToolData != nil {
				if tCallID == "" {
					tCallID = m.ToolData.ID
				}
				if tName == "" {
					tName = m.ToolData.Name
				}
				if tInput == "" {
					tInput = compactRawJSON(m.ToolData.Input)
				}
			}
			msgs = append(msgs, agentsdk.Message{
				Index:       len(msgs),
				Role:        effRole,
				Content:     plain,
				Reasoning:   m.Reasoning,
				ToolCallID:  tCallID,
				ToolName:    tName,
				ToolInput:   tInput,
				TimestampMs: tsMs,
			})
			continue
		}

		// Case 2: content is an array of JCode ContentBlock objects.
		var blocks []jcodeContentBlock
		if json.Unmarshal(m.Content, &blocks) == nil {
			var textBuf strings.Builder
			var reasoningBuf strings.Builder

			flushText := func() {
				txt := textBuf.String()
				rsn := strings.TrimSpace(reasoningBuf.String())
				textBuf.Reset()
				reasoningBuf.Reset()
				if txt == "" && rsn == "" {
					return
				}
				if (effRole == "user" || effRole == "system") && isJCodeInternalNoise(txt) && rsn == "" {
					return
				}
				msgs = append(msgs, agentsdk.Message{
					Index:       len(msgs),
					Role:        effRole,
					Content:     txt,
					Reasoning:   rsn,
					TimestampMs: tsMs,
				})
			}

			for _, b := range blocks {
				switch b.Type {
				case "text":
					if isJCodeInternalNoise(b.Text) {
						continue
					}
					textBuf.WriteString(b.Text)
				case "reasoning", "reasoning_trace":
					if b.Text != "" {
						if reasoningBuf.Len() > 0 && !strings.HasSuffix(reasoningBuf.String(), "\n") {
							reasoningBuf.WriteByte('\n')
						}
						reasoningBuf.WriteString(b.Text)
					}
				case "tool_use":
					if b.ID != "" {
						toolMap[b.ID] = jcodeToolCallMeta{
							Name:  b.Name,
							Input: compactRawJSON(b.Input),
						}
					}
				case "tool_result":
					flushText()
					meta := toolMap[b.ToolUseID]
					tName := meta.Name
					if tName == "" {
						tName = "tool"
					}
					resText := extractBlockTextContent(b.Content)
					msgs = append(msgs, agentsdk.Message{
						Index:       len(msgs),
						Role:        "tool",
						Content:     resText,
						ToolCallID:  b.ToolUseID,
						ToolName:    tName,
						ToolInput:   meta.Input,
						TimestampMs: tsMs,
					})
				case "anthropic_thinking", "open_a_i_reasoning", "open_a_i_compaction", "image", "tool_reference":
					// Skip opaque/binary/encrypted blocks rather than dumping raw JSON into prose.
				default:
					if b.Text != "" && !isJCodeInternalNoise(b.Text) {
						textBuf.WriteString(b.Text)
					}
				}
			}
			flushText()
			continue
		}

		// Case 3: unexpected object/number fallback — extract text if object has "text" field.
		if text := extractBlockTextContent(m.Content); text != "" && !isJCodeInternalNoise(text) {
			msgs = append(msgs, agentsdk.Message{
				Index:       len(msgs),
				Role:        effRole,
				Content:     text,
				ToolCallID:  m.ToolCallID,
				ToolName:    m.ToolName,
				TimestampMs: tsMs,
			})
		}
	}
	return msgs, true
}

func sliceHistory(msgs []agentsdk.Message, offset, limit int) agentsdk.HistoryPage {
	total := len(msgs)
	if offset < 0 {
		offset = 0
	}
	if offset > total {
		offset = total
	}
	end := total
	if limit > 0 && offset+limit < end {
		end = offset + limit
	}
	return agentsdk.HistoryPage{
		Messages:   msgs[offset:end],
		TotalCount: total,
		Offset:     offset,
		HasMore:    end < total,
	}
}

func (d *Driver) CreateSession(ctx context.Context, req agentsdk.CreateSessionRequest) (agentsdk.Session, error) {
	conn, err := d.dialSocket(ctx)
	if err != nil {
		return agentsdk.Session{}, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	id := d.nextID.Add(1)
	if err := writeNDJSON(conn, map[string]any{
		"type":                   "subscribe",
		"id":                     id,
		"working_dir":            req.WorkingDir,
		"continue_on_disconnect": true,
	}); err != nil {
		return agentsdk.Session{}, err
	}
	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 32*1024), 4*1024*1024)
	for sc.Scan() {
		var frame struct {
			Type      string `json:"type"`
			SessionID string `json:"session_id"`
			Message   string `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &frame) != nil {
			continue
		}
		if frame.SessionID != "" {
			title := req.Title
			if title == "" {
				title = frame.SessionID
			}
			return agentsdk.Session{
				ID:          frame.SessionID,
				BackendID:   d.ID(),
				Title:       title,
				Status:      "idle",
				WorkingDir:  req.WorkingDir,
				UpdatedAtMs: time.Now().UnixMilli(),
				AgentLabel:  "jcode",
			}, nil
		}
		if frame.Type == "error" {
			return agentsdk.Session{}, fmt.Errorf("jcode create session: %s", frame.Message)
		}
	}
	return agentsdk.Session{}, fmt.Errorf("%w: jcode closed before session_id", agentsdk.ErrUnavailable)
}

func (d *Driver) SendTurn(ctx context.Context, req agentsdk.TurnRequest, emit agentsdk.EventSink) (agentsdk.TurnResult, error) {
	conn, err := d.dialSocket(ctx)
	if err != nil {
		return agentsdk.TurnResult{}, err
	}
	turnID := fmt.Sprintf("jc-turn-%d", time.Now().UnixNano())

	// Always attach with continue_on_disconnect: true (non-negotiable rule).
	resumeID := d.nextID.Add(1)
	if err := writeNDJSON(conn, map[string]any{
		"type":                   "subscribe",
		"id":                     resumeID,
		"target_session_id":      req.SessionID,
		"continue_on_disconnect": true,
	}); err != nil {
		_ = conn.Close()
		return agentsdk.TurnResult{}, err
	}
	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	if err := waitForJCodeAckOrDone(sc, resumeID); err != nil {
		_ = conn.Close()
		return agentsdk.TurnResult{}, err
	}
	_ = conn.SetReadDeadline(time.Time{})

	msgID := d.nextID.Add(1)
	msgFrame := map[string]any{
		"type":       "message",
		"id":         msgID,
		"session_id": req.SessionID,
		"content":    req.Text,
	}
	if req.ExpectedTurnID != "" {
		msgFrame["expected_turn_id"] = req.ExpectedTurnID
	}
	if err := writeNDJSON(conn, msgFrame); err != nil {
		_ = conn.Close()
		return agentsdk.TurnResult{}, err
	}

	d.mu.Lock()
	d.conns[req.SessionID] = conn
	d.mu.Unlock()

	if emit != nil {
		emit(agentsdk.Event{
			Kind:        "turn_started",
			SessionID:   req.SessionID,
			TurnID:      turnID,
			OperationID: req.OperationID,
			Status:      "working",
			ObservedMs:  time.Now().UnixMilli(),
		})
	}

	go func() {
		defer func() {
			d.mu.Lock()
			if d.conns[req.SessionID] == conn {
				delete(d.conns, req.SessionID)
			}
			d.mu.Unlock()
			_ = conn.Close()
		}()
		liveInputs := make(map[string]string)
		for sc.Scan() {
			var f struct {
				ID          uint64          `json:"id"`
				Type        string          `json:"type"`
				Text        string          `json:"text"`
				CallID      string          `json:"call_id"`
				Name        string          `json:"name"`
				Input       json.RawMessage `json:"input"`
				Output      string          `json:"output"`
				Message     string          `json:"message"`
				RequestID   string          `json:"request_id"`
				Description string          `json:"description"`
			}
			if json.Unmarshal(sc.Bytes(), &f) != nil {
				continue
			}
			now := time.Now().UnixMilli()
			switch f.Type {
			case "text_delta":
				if emit != nil {
					emit(agentsdk.Event{Kind: "text_delta", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, Text: f.Text, ObservedMs: now})
				}
			case "reasoning_delta":
				if emit != nil {
					emit(agentsdk.Event{Kind: "reasoning_delta", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, Text: f.Text, ObservedMs: now})
				}
			case "tool_start":
				inStr := compactRawJSON(f.Input)
				if f.CallID != "" && inStr != "" {
					liveInputs[f.CallID] = inStr
				}
				if emit != nil {
					emit(agentsdk.Event{Kind: "tool_start", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, CallID: f.CallID, ToolName: f.Name, ToolInput: inStr, ObservedMs: now})
				}
			case "tool_call":
				inStr := compactRawJSON(f.Input)
				if f.CallID != "" && inStr != "" {
					liveInputs[f.CallID] = inStr
				}
			case "tool_done":
				inStr := compactRawJSON(f.Input)
				if inStr == "" && f.CallID != "" {
					inStr = liveInputs[f.CallID]
				}
				if emit != nil {
					emit(agentsdk.Event{Kind: "tool_done", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, CallID: f.CallID, ToolName: f.Name, ToolInput: inStr, ToolOutput: f.Output, ObservedMs: now})
				}
			case "permission_request":
				if emit != nil {
					emit(agentsdk.Event{Kind: "permission_request", SessionID: req.SessionID, TurnID: turnID, RequestID: f.RequestID, ToolName: f.Name, Description: f.Description, ObservedMs: now})
				}
			case "done", "turn_done":
				if f.ID == resumeID {
					continue
				}
				if emit != nil {
					emit(agentsdk.Event{Kind: "turn_done", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, Status: "done", ObservedMs: now})
				}
				return
			case "cancelled", "turn_stopped":
				if emit != nil {
					if f.Message != "" {
						emit(agentsdk.Event{Kind: "error", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, Error: f.Message, ObservedMs: now})
					} else {
						emit(agentsdk.Event{Kind: "turn_stopped", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, Status: "stopped", ObservedMs: now})
					}
				}
				return
			case "error":
				if emit != nil {
					emit(agentsdk.Event{Kind: "error", SessionID: req.SessionID, TurnID: turnID, OperationID: req.OperationID, Error: f.Message, ObservedMs: now})
				}
				return
			}
		}
	}()

	return agentsdk.TurnResult{
		TurnID:   turnID,
		Accepted: true,
		Status:   "working",
	}, nil
}

// CancelTurn sends an explicit cancel for this session only (never triggered by disconnect).
func (d *Driver) CancelTurn(ctx context.Context, sessionID string) error {
	d.mu.Lock()
	conn := d.conns[sessionID]
	d.mu.Unlock()
	if conn != nil {
		return writeNDJSON(conn, map[string]any{
			"type":       "cancel",
			"id":         d.nextID.Add(1),
			"session_id": sessionID,
		})
	}
	c, err := d.dialSocket(ctx)
	if err != nil {
		return err
	}
	defer c.Close()
	return writeNDJSON(c, map[string]any{
		"type":       "cancel",
		"id":         d.nextID.Add(1),
		"session_id": sessionID,
	})
}

func waitForJCodeAckOrDone(sc *bufio.Scanner, targetID uint64) error {
	for sc.Scan() {
		var frame struct {
			ID      uint64 `json:"id"`
			Type    string `json:"type"`
			Message string `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &frame) != nil {
			continue
		}
		if frame.ID != 0 && frame.ID != targetID {
			continue
		}
		if frame.Type == "error" {
			return fmt.Errorf("jcode: %s", frame.Message)
		}
		if frame.Type == "done" || frame.Type == "model_changed" || frame.Type == "reasoning_effort_changed" {
			return nil
		}
	}
	if err := sc.Err(); err != nil {
		return err
	}
	return fmt.Errorf("%w: jcode closed before done", agentsdk.ErrUnavailable)
}

func (d *Driver) ListModels(ctx context.Context) ([]agentsdk.ModelRoute, error) {
	conn, err := d.dialSocket(ctx)
	if err != nil {
		return []agentsdk.ModelRoute{}, nil
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))

	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)

	subID := d.nextID.Add(1)
	if err := writeNDJSON(conn, map[string]any{
		"type":                   "subscribe",
		"id":                     subID,
		"working_dir":            os.TempDir(),
		"continue_on_disconnect": true,
	}); err != nil {
		return nil, err
	}
	if err := waitForJCodeAckOrDone(sc, subID); err != nil {
		return []agentsdk.ModelRoute{}, nil
	}

	catID := d.nextID.Add(1)
	if err := writeNDJSON(conn, map[string]any{
		"type":                    "get_model_catalog",
		"id":                      catID,
		"subscribe_usage_updates": false,
	}); err != nil {
		return nil, err
	}
	for sc.Scan() {
		var frame struct {
			ID             uint64 `json:"id"`
			Type           string `json:"type"`
			Message        string `json:"message"`
			AvailableModel []string `json:"available_models"`
			AvailRoutes    []struct {
				Model     string `json:"model"`
				Provider  string `json:"provider"`
				APIMethod string `json:"api_method"`
				Available bool   `json:"available"`
				Detail    string `json:"detail"`
			} `json:"available_model_routes"`
			Routes []struct {
				Model     string `json:"model"`
				Provider  string `json:"provider"`
				APIMethod string `json:"api_method"`
				Available bool   `json:"available"`
				Detail    string `json:"detail"`
			} `json:"routes"`
		}
		if json.Unmarshal(sc.Bytes(), &frame) != nil {
			continue
		}
		if frame.Type == "error" && (frame.ID == 0 || frame.ID == catID) {
			return []agentsdk.ModelRoute{}, nil
		}
		rawRoutes := frame.AvailRoutes
		if len(rawRoutes) == 0 {
			rawRoutes = frame.Routes
		}
		if len(rawRoutes) > 0 {
			out := make([]agentsdk.ModelRoute, 0, len(rawRoutes))
			for _, r := range rawRoutes {
				out = append(out, agentsdk.ModelRoute{
					Model:     r.Model,
					Provider:  r.Provider,
					APIMethod: r.APIMethod,
					Available: r.Available,
					Detail:    r.Detail,
				})
			}
			return out, nil
		}
		if len(frame.AvailableModel) > 0 && (frame.ID == 0 || frame.ID == catID) {
			out := make([]agentsdk.ModelRoute, 0, len(frame.AvailableModel))
			for _, m := range frame.AvailableModel {
				out = append(out, agentsdk.ModelRoute{
					Model:     m,
					Available: true,
				})
			}
			return out, nil
		}
	}
	return []agentsdk.ModelRoute{}, nil
}

func (d *Driver) SetModel(ctx context.Context, sessionID, model, provider, effort string) error {
	conn, err := d.dialSocket(ctx)
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))

	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)

	resID := d.nextID.Add(1)
	if err := writeNDJSON(conn, map[string]any{
		"type":                   "subscribe",
		"id":                     resID,
		"target_session_id":      sessionID,
		"continue_on_disconnect": true,
	}); err != nil {
		return err
	}
	if err := waitForJCodeAckOrDone(sc, resID); err != nil {
		return err
	}

	if model != "" {
		mID := d.nextID.Add(1)
		if err := writeNDJSON(conn, map[string]any{
			"type":     "set_model",
			"id":       mID,
			"model":    model,
			"provider": provider,
		}); err != nil {
			return err
		}
		if err := waitForJCodeAckOrDone(sc, mID); err != nil {
			return err
		}
	}
	if effort != "" {
		eID := d.nextID.Add(1)
		if err := writeNDJSON(conn, map[string]any{
			"type":   "set_reasoning_effort",
			"id":     eID,
			"effort": effort,
		}); err != nil {
			return err
		}
		if err := waitForJCodeAckOrDone(sc, eID); err != nil {
			return err
		}
	}
	return nil
}

func (d *Driver) RespondPermission(ctx context.Context, sessionID, requestID, decision string) error {
	d.mu.Lock()
	conn := d.conns[sessionID]
	d.mu.Unlock()
	if conn != nil {
		return writeNDJSON(conn, map[string]any{
			"type":       "permission_response",
			"id":         d.nextID.Add(1),
			"session_id": sessionID,
			"request_id": requestID,
			"decision":   decision,
		})
	}
	c, err := d.dialSocket(ctx)
	if err != nil {
		return err
	}
	defer c.Close()
	return writeNDJSON(c, map[string]any{
		"type":       "permission_response",
		"id":         d.nextID.Add(1),
		"session_id": sessionID,
		"request_id": requestID,
		"decision":   decision,
	})
}

func (d *Driver) RenameSession(_ context.Context, _, _ string) error    { return nil }
func (d *Driver) ArchiveSession(_ context.Context, _ string, _ bool) error { return nil }
