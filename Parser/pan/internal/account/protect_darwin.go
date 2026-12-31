//go:build darwin

// ABC下载 macOS port. No plaintext fallback for the macOS build.
package account

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

type macProtector struct{}

func DefaultProtector() Protector { return macProtector{} }
func seal(op string, data []byte) ([]byte, error) {
	current, err := os.Executable()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, filepath.Join(filepath.Dir(current), "ABCSeal"), op, "drive")
	cmd.Stdin = bytes.NewReader(data)
	return cmd.Output()
}
func (macProtector) Protect(b []byte) ([]byte, error)   { return seal("seal", b) }
func (macProtector) Unprotect(b []byte) ([]byte, error) { return seal("open", b) }
