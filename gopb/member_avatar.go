package gopb

import (
	"bytes"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"

	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/filesystem"
	"github.com/pocketbase/pocketbase/tools/router"
	"github.com/pocketbase/pocketbase/tools/routine"
)

// maxAvatarPixels bounds what decoding a picture may cost. The file size does
// not: a 200 KB PNG can declare 40000x40000 pixels, and decoding it for the
// thumbnail took 9.6 GB of the board's memory.
const maxAvatarPixels = 4096 * 4096

// maxJPEGScans bounds the passes a JPEG makes over its pixels. An ordinary
// progressive file has about ten. A scan can be 35 bytes and still visit every
// pixel: an 85 KB file with 1,500 of them blocked the board's writes for a
// minute. Each starts with the marker FF DA, which image data cannot contain.
const maxJPEGScans = 32

// registerMemberAvatar binds the rules for the picture on a member (the
// avatar field) that the field and the collection rules cannot state.
func registerMemberAvatar(app core.App) {
	// A picture speaks for the member it shows, so a member sets or clears
	// only its own, a full member included. Comparing the record after the
	// body was applied covers every body key: avatar, avatar+ and avatar-.
	app.OnRecordCreateRequest("members").BindFunc(func(e *core.RecordRequestEvent) error {
		if isMember(e) && avatarChanged(e.Record) {
			return e.ForbiddenError("a new member sets its own picture", nil)
		}
		return e.Next()
	})
	app.OnRecordUpdateRequest("members").BindFunc(func(e *core.RecordRequestEvent) error {
		if isMember(e) && e.Auth.Id != e.Record.Id && avatarChanged(e.Record) {
			return e.ForbiddenError("only the member itself can change its picture", nil)
		}
		return e.Next()
	})
	// After the field's own checks, so only a small file of an allowed type
	// is ever decoded.
	app.OnRecordValidate("members").BindFunc(func(e *core.RecordEvent) error {
		if err := e.Next(); err != nil {
			return err
		}
		for _, file := range e.Record.GetUnsavedFiles("avatar") {
			if err := checkAvatar(file); err != nil {
				return err
			}
		}
		return nil
	})
}

// avatarChanged reports whether a save adds, replaces or removes the
// member's picture.
func avatarChanged(record *core.Record) bool {
	return len(record.GetUnsavedFiles("avatar")) > 0 ||
		record.GetString("avatar") != record.Original().GetString("avatar")
}

// checkAvatar refuses a picture the thumbnail could not be made from: one
// that costs too much to decode, or one that does not decode, for which
// PocketBase would serve the original instead. It runs inside the save, so
// its decode holds up every other write.
func checkAvatar(file *filesystem.File) error {
	unreadable := router.NewBadRequestError("the picture could not be read; save it as a PNG or JPEG and try again", nil)
	reader, err := file.Reader.Open()
	if err != nil {
		return err
	}
	defer reader.Close()
	data, err := io.ReadAll(reader)
	if err != nil {
		return err
	}
	config, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return unreadable
	}
	if int64(config.Width)*int64(config.Height) > maxAvatarPixels {
		return router.NewBadRequestError("the picture has too many pixels; the limit is 16 megapixels (4096x4096)", nil)
	}
	if format == "jpeg" && bytes.Count(data, []byte{0xFF, 0xDA}) > maxJPEGScans {
		return router.NewBadRequestError("the picture takes too long to read; save it as a PNG and try again", nil)
	}
	// Wrapped as PocketBase wraps its own decoding: a decoder may panic.
	if err := routine.SafeWrap(func() error {
		_, _, err := image.Decode(bytes.NewReader(data))
		return err
	})(); err != nil {
		return unreadable
	}
	return nil
}
