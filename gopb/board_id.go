package gopb

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// BoardHeader carries this server's board id on every response (LLL-925).
// Local boards all default to one address, so a url does not say which
// board answers; the CLI reads this from /api/health before it sends a token.
const BoardHeader = "Lll-Board"

// boardID is the data directory's board id, created on first boot and kept
// in <dataDir>/board_id. It names the database, so it survives restarts and
// port moves, and a new data directory is a new board.
func boardID(dataDir string) (string, error) {
	path := filepath.Join(dataDir, "board_id")
	if data, err := os.ReadFile(path); err == nil {
		if id := strings.TrimSpace(string(data)); id != "" {
			return id, nil
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	raw := make([]byte, 8)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	id := "b-" + hex.EncodeToString(raw)
	if err := os.MkdirAll(dataDir, 0o755); err != nil {
		return "", err
	}
	if err := os.WriteFile(path, []byte(id+"\n"), 0o644); err != nil {
		return "", err
	}
	return id, nil
}

// ServerBoard is the board id the server at base reports, "" when it
// reports none (an older server) or does not answer within two seconds.
// It sends no credential. The header is read from any status and any
// responder: this tells honest boards apart, it does not authenticate one.
func ServerBoard(base string) string {
	board, _ := ProbeBoard(base)
	return board
}

// ProbeBoard is ServerBoard, and whether the server answered at all: a
// server that sends no id is a fact, one that did not answer may next time.
func ProbeBoard(base string) (string, bool) {
	client := http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get(strings.TrimRight(base, "/") + "/api/health")
	if err != nil {
		return "", false
	}
	resp.Body.Close()
	return resp.Header.Get(BoardHeader), true
}

// boardVerdicts is this process's answer, per base url, to "may a token go
// there?" (LLL-925): "" for yes, else the refusal. The CLI's board check
// records it; the one function that sets an Authorization header reads it,
// so a request path that skipped the check sends no token to a local board.
var boardVerdicts = struct {
	sync.Mutex
	byBase map[string]string
}{byBase: map[string]string{}}

// SetBoardVerdict records the board check's answer for base.
func SetBoardVerdict(base, refusal string) {
	boardVerdicts.Lock()
	defer boardVerdicts.Unlock()
	boardVerdicts.byBase[strings.TrimRight(base, "/")] = refusal
}

// BoardVerdict is the recorded answer for base, and whether one was recorded.
func BoardVerdict(base string) (string, bool) {
	boardVerdicts.Lock()
	defer boardVerdicts.Unlock()
	refusal, ok := boardVerdicts.byBase[strings.TrimRight(base, "/")]
	return refusal, ok
}

// StoredBoardID is the board id kept in dataDir, "" when it has none yet. It
// creates nothing: `lll up` reads it to tell whether a server already running
// at its address is this directory's board (LLL-925).
func StoredBoardID(dataDir string) string {
	data, err := os.ReadFile(filepath.Join(dataDir, "board_id"))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}
