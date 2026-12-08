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

// ProbeBoard tells "answered without an id" (an older server) apart from
// "did not answer" (LLL-925): only the first is a final answer.
func TestProbeBoardSaysWhetherTheServerAnswered(t *testing.T) {
	marked := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set(BoardHeader, "b-one")
	}))
	defer marked.Close()
	if board, answered := ProbeBoard(marked.URL); board != "b-one" || !answered {
		t.Fatalf("marked server: %q %v", board, answered)
	}
	old := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer old.Close()
	if board, answered := ProbeBoard(old.URL); board != "" || !answered {
		t.Fatalf("server with no id: %q %v", board, answered)
	}
	gone := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	url := gone.URL
	gone.Close()
	if board, answered := ProbeBoard(url); board != "" || answered {
		t.Fatalf("closed server: %q %v", board, answered)
	}
}

// BoardCheck keeps only a final answer: a refusal for a server that did not
// answer is asked again on the next request, so a long-lived process
// recovers; a final answer is kept and the check does not run again.
func TestBoardCheckKeepsOnlyAFinalAnswer(t *testing.T) {
	s := NewSession("")
	calls := 0
	answers := []struct {
		refusal string
		final   bool
	}{{"no answer", false}, {"", true}, {"wrong board", true}}
	check := func() (string, bool) {
		a := answers[calls]
		calls++
		return a.refusal, a.final
	}
	if got := s.BoardCheck(check); got != "no answer" {
		t.Fatalf("first: %q", got)
	}
	if got := s.BoardCheck(check); got != "" {
		t.Fatalf("second, after a non-final answer: %q", got)
	}
	if got := s.BoardCheck(check); got != "" || calls != 2 {
		t.Fatalf("third: %q after %d checks; a final answer must be kept", got, calls)
	}
}

func TestStoredBoardIDReadsWithoutCreating(t *testing.T) {
	dir := t.TempDir()
	if got := StoredBoardID(dir); got != "" {
		t.Fatalf("empty dir: %q", got)
	}
	id, _ := boardID(dir)
	if got := StoredBoardID(dir); got != id {
		t.Fatalf("stored %q, read %q", id, got)
	}
}
