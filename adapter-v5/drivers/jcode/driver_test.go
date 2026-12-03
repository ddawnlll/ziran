package jcodedriver

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestResolveSocketPathPrefersExistingTempDirOverMissingHome(t *testing.T) {
	tmp := t.TempDir()
	jcodeHome := t.TempDir()
	sock := filepath.Join(tmp, "jcode.sock")
	if err := os.WriteFile(sock, []byte{}, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("JCODE_SOCKET", "")
	t.Setenv("JCODE_HOME", "")
	t.Setenv("XDG_RUNTIME_DIR", "")
	t.Setenv("TMPDIR", tmp)

	got := resolveSocketPath("", jcodeHome)
	if got != sock {
		t.Fatalf("expected %q, got %q", sock, got)
	}
}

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
