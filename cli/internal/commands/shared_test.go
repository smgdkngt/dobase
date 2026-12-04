package commands

import (
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/smgdkngt/dobase/cli/internal/api"
)

type stubDownloadAPI struct {
	downloadToCalled bool
	downloadToErr    error
	body             string
}

func (s *stubDownloadAPI) Call(string, map[string]any) (api.Value, error) { return api.Null, nil }
func (s *stubDownloadAPI) Upload(string, []api.FilePart, []api.Param) (api.Value, error) {
	return api.Null, nil
}
func (s *stubDownloadAPI) Download(path, destination string) (string, error) {
	return "", os.WriteFile(destination, []byte(s.body), 0o644)
}
func (s *stubDownloadAPI) DownloadTo(_ string, dst io.Writer) (string, int64, error) {
	s.downloadToCalled = true
	if s.downloadToErr != nil {
		return "", 0, s.downloadToErr
	}
	n, err := dst.Write([]byte(s.body))
	return "", int64(n), err
}

func TestSaveAttachmentUsesOExclAgainstDanglingSymlinkAndCleansUpOnError(t *testing.T) {
	dir := t.TempDir()
	target := filepath.Join(dir, "target.txt")
	link := filepath.Join(dir, "file.txt")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}

	stub := &stubDownloadAPI{body: "secret"}
	err := saveAttachment(stub, "/download/1", link, false)
	if err == nil || !strings.Contains(err.Error(), "already exists") {
		t.Fatalf("saveAttachment on dangling symlink: got %v", err)
	}
	if stub.downloadToCalled {
		t.Errorf("DownloadTo should not be called when O_EXCL fails")
	}
	if _, err := os.Lstat(target); !os.IsNotExist(err) {
		t.Errorf("target file should not exist: %v", err)
	}

	// Failed download removes the newly created partial file
	dest := filepath.Join(dir, "partial.txt")
	failing := &stubDownloadAPI{downloadToErr: api.Failf("boom")}
	if err := saveAttachment(failing, "/download/2", dest, false); err == nil || err.Error() != "boom" {
		t.Fatalf("expected boom, got %v", err)
	}
	if _, err := os.Lstat(dest); !os.IsNotExist(err) {
		t.Errorf("partial file should have been removed: %v", err)
	}
}
