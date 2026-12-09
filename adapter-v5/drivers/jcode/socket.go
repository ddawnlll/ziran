package jcodedriver

import (
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"time"
)

// Match the pinned JCode daemon's runtime_dir and socket_path. An explicit
// override is authoritative: falling through to a different daemon can mix
// production and staging sessions. Resolve on each operation, not at startup.
func resolveSocketPath(explicit string) string {
	if explicit != "" {
		return explicit
	}
	if path := os.Getenv("JCODE_SOCKET"); path != "" {
		return path
	}
	if dir := os.Getenv("JCODE_RUNTIME_DIR"); dir != "" {
		return filepath.Join(dir, "jcode.sock")
	}
	if dir := os.Getenv("XDG_RUNTIME_DIR"); dir != "" {
		return filepath.Join(dir, "jcode.sock")
	}
	if runtime.GOOS == "darwin" {
		if dir := os.Getenv("TMPDIR"); dir != "" {
			return filepath.Join(dir, "jcode.sock")
		}
	}
	return filepath.Join(os.TempDir(), "jcode-"+strconv.Itoa(os.Geteuid()), "jcode.sock")
}

func dialJCodeSocket(ctx context.Context, explicit string) (net.Conn, error) {
	path := resolveSocketPath(explicit)
	dialer := net.Dialer{Timeout: 3 * time.Second}
	conn, err := dialer.DialContext(ctx, "unix", path)
	if err != nil {
		return nil, fmt.Errorf("JCode daemon unavailable at %s: %w; start jcode serve with the same runtime environment or configure JCODE_SOCKET", path, err)
	}
	return conn, nil
}
