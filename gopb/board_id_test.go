package gopb

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestBoardIDIsStablePerDataDir(t *testing.T) {
	a := t.TempDir()
	first, err := boardID(a)
	if err != nil || first == "" {
		t.Fatalf("boardID: %q %v", first, err)
	}
	again, _ := boardID(a)
	if again != first {
		t.Fatalf("board id changed across boots: %q then %q", first, again)
	}
	other, _ := boardID(t.TempDir())
	if other == first {
		t.Fatalf("two data directories share board id %q", first)
	}
}

func TestServerBoardReadsTheHeader(t *testing.T) {
	var auth []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth = append(auth, r.Header.Get("Authorization"))
		w.Header().Set(BoardHeader, "b-1")
	}))
	defer srv.Close()
	if got := ServerBoard(srv.URL); got != "b-1" {
		t.Fatalf("ServerBoard = %q", got)
	}
	if len(auth) != 1 || auth[0] != "" {
		t.Fatalf("the probe must send no credential, sent %q", auth)
	}
	old := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer old.Close()
	if got := ServerBoard(old.URL); got != "" {
		t.Fatalf("an older server reports no board, got %q", got)
	}
}
