package gopb

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/jpeg"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
)

// A 1x1 PNG.
const tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

// avatarFixture is a board whose update rule lets members edit each other, so
// only the picture rules stand between them.
type avatarFixture struct {
	creatorFixture
	mux http.Handler
}

func newAvatarFixture(t *testing.T) avatarFixture {
	t.Helper()
	f := newCreatorFixture(t)
	rule := `@request.auth.id != ""`
	f.members.CreateRule, f.members.UpdateRule, f.members.ViewRule = &rule, &rule, &rule
	f.members.Fields.Add(&core.FileField{
		Name: "avatar", MaxSelect: 1, MaxSize: 1 << 20, Protected: true,
		MimeTypes: []string{"image/png", "image/jpeg", "image/gif", "image/webp"},
	})
	if err := f.app.Save(f.members); err != nil {
		t.Fatal(err)
	}
	registerMemberUpdateTx(f.app)
	routes, err := apis.NewRouter(f.app)
	if err != nil {
		t.Fatal(err)
	}
	mux, err := routes.BuildMux()
	if err != nil {
		t.Fatal(err)
	}
	return avatarFixture{f, mux}
}

// send writes a member record as actor; an empty id creates one.
func (f avatarFixture) send(t *testing.T, actor *core.Record, id string, body []byte, contentType string) (int, string) {
	t.Helper()
	token, err := f.reload(t, actor).NewAuthToken()
	if err != nil {
		t.Fatal(err)
	}
	method, path := http.MethodPost, "/api/collections/members/records"
	if id != "" {
		method, path = http.MethodPatch, path+"/"+id
	}
	request := httptest.NewRequest(method, path, bytes.NewReader(body))
	request.Header.Set("Content-Type", contentType)
	request.Header.Set("Authorization", "Bearer "+token)
	out := httptest.NewRecorder()
	f.mux.ServeHTTP(out, request)
	return out.Code, out.Body.String()
}

func (f avatarFixture) upload(t *testing.T, actor *core.Record, id, field, name string, data []byte, values map[string]string) (int, string) {
	t.Helper()
	var form bytes.Buffer
	writer := multipart.NewWriter(&form)
	for key, value := range values {
		if err := writer.WriteField(key, value); err != nil {
			t.Fatal(err)
		}
	}
	part, err := writer.CreateFormFile(field, name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(data); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return f.send(t, actor, id, form.Bytes(), writer.FormDataContentType())
}

// A member changes only its own picture, whatever body key names it, even
// when the update rule lets it edit the other member.
func TestOnlyTheMemberChangesItsPicture(t *testing.T) {
	f := newAvatarFixture(t)
	mux := f.mux
	patch := func(actor, target *core.Record, body []byte, contentType string) int {
		t.Helper()
		code, _ := f.send(t, actor, target.Id, body, contentType)
		return code
	}
	upload := func(actor, target *core.Record, field, name string, data []byte) int {
		t.Helper()
		code, _ := f.upload(t, actor, target.Id, field, name, data, nil)
		return code
	}
	png, err := base64.StdEncoding.DecodeString(tinyPNG)
	if err != nil {
		t.Fatal(err)
	}
	stored := func(m *core.Record) string { return f.reload(t, m).GetString("avatar") }

	for _, m := range []*core.Record{f.human, f.coord} {
		if code := upload(m, m, "avatar", "me.png", png); code != http.StatusOK || !strings.HasSuffix(stored(m), ".png") {
			t.Fatalf("own picture: %d, stored %q", code, stored(m))
		}
	}
	mine := stored(f.human)
	for _, field := range []string{"avatar", "avatar+"} {
		if code := upload(f.other, f.human, field, "fake.png", png); code != http.StatusForbidden {
			t.Errorf("another member set %s: %d", field, code)
		}
	}
	for _, body := range []string{`{"avatar":null}`, `{"avatar":""}`, `{"avatar-":"` + mine + `"}`} {
		if code := patch(f.other, f.human, []byte(body), "application/json"); code != http.StatusForbidden {
			t.Errorf("another member sent %s: %d", body, code)
		}
	}
	if stored(f.human) != mine {
		t.Fatalf("another member changed the picture to %q", stored(f.human))
	}
	// Without a login the address alone does not open the picture.
	read := func(query string) int {
		out := httptest.NewRecorder()
		mux.ServeHTTP(out, httptest.NewRequest(http.MethodGet, "/api/files/members/"+f.human.Id+"/"+mine+query, nil))
		return out.Code
	}
	if code := read(""); code != http.StatusNotFound {
		t.Errorf("a visitor read the picture: %d", code)
	}
	fileToken, err := f.reload(t, f.other).NewFileToken()
	if err != nil {
		t.Fatal(err)
	}
	if code := read("?token=" + fileToken); code != http.StatusOK {
		t.Errorf("another member could not read the picture: %d", code)
	}
	// The rest of a full member's edits still pass.
	if code := patch(f.other, f.human, []byte(`{"emailVisibility":true}`), "application/json"); code != http.StatusOK {
		t.Errorf("an edit without a picture: %d", code)
	}
	svg := []byte(`<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>`)
	if code := upload(f.human, f.human, "avatar", "me.svg", svg); code != http.StatusBadRequest || stored(f.human) != mine {
		t.Errorf("an SVG: %d, stored %q", code, stored(f.human))
	}
	if code := patch(f.human, f.human, []byte(`{"avatar":null}`), "application/json"); code != http.StatusOK || stored(f.human) != "" {
		t.Errorf("removing it: %d, stored %q", code, stored(f.human))
	}
}

// pngDeclaring is a PNG that is only a header: it names a size and holds no
// pixels.
func pngDeclaring(width, height uint32) []byte {
	chunk := []byte("IHDR")
	chunk = binary.BigEndian.AppendUint32(chunk, width)
	chunk = binary.BigEndian.AppendUint32(chunk, height)
	chunk = append(chunk, 1, 0, 0, 0, 0)
	out := binary.BigEndian.AppendUint32([]byte("\x89PNG\r\n\x1a\n"), 13)
	out = append(out, chunk...)
	return binary.BigEndian.AppendUint32(out, crc32.ChecksumIEEE(chunk))
}

// A small file can declare a picture whose decoding would exhaust the
// server's memory, and one that does not decode would be served whole in
// place of its thumbnail. Both are refused at the door.
func TestAPictureThatCannotBecomeAThumbnailIsRefused(t *testing.T) {
	f := newAvatarFixture(t)
	// Go stops reading at the end of the picture, so these scan markers after
	// it cost nothing here and only the count refuses the file.
	var manyScans bytes.Buffer
	if err := jpeg.Encode(&manyScans, image.NewGray(image.Rect(0, 0, 8, 8)), nil); err != nil {
		t.Fatal(err)
	}
	manyScans.Write(bytes.Repeat([]byte{0xFF, 0xDA}, maxJPEGScans))
	for _, c := range []struct {
		name string
		data []byte
		want string
	}{
		{"huge", pngDeclaring(40000, 40000), "too many pixels"},
		{"one row over", pngDeclaring(4096, 4097), "too many pixels"},
		{"at the limit but empty", pngDeclaring(4096, 4096), "could not be read"},
		{"JPEG with too many scans", manyScans.Bytes(), "takes too long to read"},
		{"cut-off GIF", []byte("GIF89a\x01\x00\x01\x00\x00\x00\x00"), "could not be read"},
	} {
		code, body := f.upload(t, f.human, f.human.Id, "avatar", "me.png", c.data, nil)
		if code != http.StatusBadRequest || !strings.Contains(body, c.want) {
			t.Errorf("%s: %d %s", c.name, code, body)
		}
	}
	if got := f.reload(t, f.human).GetString("avatar"); got != "" {
		t.Errorf("stored %q", got)
	}
}

func TestAMemberCannotCreateAnotherWithAPicture(t *testing.T) {
	f := newAvatarFixture(t)
	png, err := base64.StdEncoding.DecodeString(tinyPNG)
	if err != nil {
		t.Fatal(err)
	}
	values := map[string]string{"name": "newcomer", "email": "newcomer@example.com", "password": "long-enough-1", "passwordConfirm": "long-enough-1"}
	if code, body := f.upload(t, f.human, "", "avatar", "you.png", png, values); code != http.StatusForbidden || !strings.Contains(body, "its own picture") {
		t.Errorf("created with a picture: %d %s", code, body)
	}
}

// Save writes every column, so a save that loaded the member before its
// picture changed must not write the old picture back.
func TestAStaleSaveKeepsTheNewPicture(t *testing.T) {
	f := newAvatarFixture(t)
	png, err := base64.StdEncoding.DecodeString(tinyPNG)
	if err != nil {
		t.Fatal(err)
	}
	for _, before := range []string{"no picture", "an older picture"} {
		stale := f.reload(t, f.human)
		if code, body := f.upload(t, f.human, f.human.Id, "avatar", "me.png", png, nil); code != http.StatusOK {
			t.Fatalf("%s: upload %d %s", before, code, body)
		}
		current := f.reload(t, f.human).GetString("avatar")
		stale.Set("emailVisibility", true)
		if err := f.app.Save(stale); err != nil {
			t.Fatalf("%s: stale save: %v", before, err)
		}
		if got := f.reload(t, f.human).GetString("avatar"); got == "" || got != current {
			t.Errorf("%s: a stale save left %q, want %q", before, got, current)
		}
	}
}
