package jcodedriver

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"testing"
)

func clearSocketEnv(t *testing.T) {
	t.Helper()
	for _, key := range []string{"JCODE_SOCKET", "JCODE_RUNTIME_DIR", "XDG_RUNTIME_DIR", "JCODE_HOME"} {
		t.Setenv(key, "")
	}
}

func TestSocketPathPrecedence(t *testing.T) {
	clearSocketEnv(t)
	tmp := t.TempDir()
	t.Setenv("TMPDIR", tmp)
	want := filepath.Join(tmp, "jcode-"+strconv.Itoa(os.Geteuid()), "jcode.sock")
	if runtime.GOOS == "darwin" {
		want = filepath.Join(tmp, "jcode.sock")
	}
	if got := resolveSocketPath(""); got != want {
		t.Fatalf("default: got %q, want %q", got, want)
	}
	t.Setenv("JCODE_HOME", filepath.Join(tmp, "home"))
	if got := resolveSocketPath(""); got != want {
		t.Fatalf("JCODE_HOME must not change daemon runtime: %q", got)
	}
	t.Setenv("XDG_RUNTIME_DIR", filepath.Join(tmp, "xdg"))
	if got := resolveSocketPath(""); got != filepath.Join(tmp, "xdg", "jcode.sock") {
		t.Fatalf("XDG runtime: %q", got)
	}
	t.Setenv("JCODE_RUNTIME_DIR", filepath.Join(tmp, "runtime"))
	if got := resolveSocketPath(""); got != filepath.Join(tmp, "runtime", "jcode.sock") {
		t.Fatalf("JCode runtime: %q", got)
	}
	t.Setenv("JCODE_SOCKET", filepath.Join(tmp, "custom.sock"))
	if got := resolveSocketPath(""); got != filepath.Join(tmp, "custom.sock") {
		t.Fatalf("environment override: %q", got)
	}
	if got := resolveSocketPath("explicit.sock"); got != "explicit.sock" {
		t.Fatalf("explicit override: %q", got)
	}
}

func TestSocketRecoversAfterDaemonStartsAndRestarts(t *testing.T) {
	clearSocketEnv(t)
	// Short paths are necessary for Unix-domain sockets on macOS.
	dir, err := os.MkdirTemp("/tmp", "jc-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	t.Setenv("JCODE_RUNTIME_DIR", dir)
	path := filepath.Join(dir, "jcode.sock")
	ctx := context.Background()
	assertUnavailable := func() {
		t.Helper()
		if conn, err := dialJCodeSocket(ctx, ""); err == nil {
			conn.Close()
			t.Fatal("connected to unavailable daemon")
		}
	}
	assertUnavailable()
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
	assertUnavailable()
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		ln, err := net.Listen("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		conn, err := dialJCodeSocket(ctx, "")
		if err != nil {
			ln.Close()
			t.Fatal(err)
		}
		conn.Close()
		ln.Close()
		assertUnavailable()
	}
}

func TestExplicitMissingSocketNeverFallsThroughToAnotherDaemon(t *testing.T) {
	clearSocketEnv(t)
	dir, err := os.MkdirTemp("/tmp", "jc-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	t.Setenv("JCODE_RUNTIME_DIR", dir)
	ln, err := net.Listen("unix", filepath.Join(dir, "jcode.sock"))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	missing := filepath.Join(dir, "missing.sock")
	if conn, err := dialJCodeSocket(context.Background(), missing); err == nil {
		conn.Close()
		t.Fatal("explicit path silently fell through")
	}
	t.Setenv("JCODE_SOCKET", missing)
	if conn, err := dialJCodeSocket(context.Background(), ""); err == nil {
		conn.Close()
		t.Fatal("environment override silently fell through")
	}
}
