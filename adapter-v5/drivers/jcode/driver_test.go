package jcodedriver

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"dev.ziran/adapter-v5/agentsdk"
)

func TestListModelsSubscribesAndParsesAvailableModelRoutes(t *testing.T) {
	tmp, err := os.MkdirTemp("/tmp", "jc-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tmp)
	sock := filepath.Join(tmp, "jcode.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		sc := bufio.NewScanner(conn)
		for sc.Scan() {
			var req struct {
				ID   uint64 `json:"id"`
				Type string `json:"type"`
			}
			if json.Unmarshal(sc.Bytes(), &req) != nil {
				continue
			}
			switch req.Type {
			case "subscribe":
				_ = writeNDJSON(conn, map[string]any{"type": "ack", "id": req.ID})
				_ = writeNDJSON(conn, map[string]any{"type": "done", "id": req.ID})
			case "get_model_catalog":
				_ = writeNDJSON(conn, map[string]any{"type": "ack", "id": req.ID})
				_ = writeNDJSON(conn, map[string]any{
					"type": "history",
					"id":   req.ID,
					"available_model_routes": []map[string]any{
						{"model": "gemini-4-hydrogen", "provider": "Google", "available": true},
						{"model": "claude-opus-5", "provider": "Anthropic", "available": false, "detail": "no API key"},
					},
				})
			}
		}
	}()

	d := New(Config{SocketPath: sock, SessionsDir: tmp})
	routes, err := d.ListModels(context.Background())
	if err != nil {
		t.Fatalf("ListModels error: %v", err)
	}
	if len(routes) != 2 {
		t.Fatalf("expected 2 routes, got %d", len(routes))
	}
	if routes[0].Model != "gemini-4-hydrogen" || !routes[0].Available {
		t.Fatalf("unexpected first route: %+v", routes[0])
	}
}

func TestCreateSessionAfterSocketAppears(t *testing.T) {
	clearSocketEnv(t)
	dir, err := os.MkdirTemp("/tmp", "jc-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	t.Setenv("JCODE_RUNTIME_DIR", dir)
	t.Setenv("HOME", dir)
	d := New(Config{SessionsDir: dir})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	req := agentsdk.CreateSessionRequest{Title: "New thread"}
	if _, err := d.CreateSession(ctx, req); err == nil {
		t.Fatal("expected unavailable daemon")
	}
	ln, err := net.Listen("unix", filepath.Join(dir, "jcode.sock"))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	request := make(chan map[string]any, 1)
	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
		var frame map[string]any
		if json.NewDecoder(conn).Decode(&frame) != nil {
			return
		}
		request <- frame
		_ = writeNDJSON(conn, map[string]any{"type": "history", "id": frame["id"], "session_id": "new-thread"})
	}()
	sess, err := d.CreateSession(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	if sess.ID != "new-thread" || sess.WorkingDir != dir {
		t.Fatalf("unexpected session: %+v", sess)
	}
	select {
	case frame := <-request:
		if frame["type"] != "subscribe" || frame["working_dir"] != dir || frame["continue_on_disconnect"] != true {
			t.Fatalf("unexpected subscribe: %+v", frame)
		}
	case <-ctx.Done():
		t.Fatal("missing subscribe")
	}
}
