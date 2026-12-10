package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"google.golang.org/protobuf/proto"
)

func imageMsg(mime string, length uint64) *waE2E.Message {
	return &waE2E.Message{ImageMessage: &waE2E.ImageMessage{
		Mimetype: proto.String(mime), FileLength: proto.Uint64(length), Caption: proto.String("vendo"),
	}}
}

func gifVideo() *waE2E.Message {
	return &waE2E.Message{VideoMessage: &waE2E.VideoMessage{
		Mimetype: proto.String("video/mp4"), GifPlayback: proto.Bool(true),
	}}
}

func animatedSticker(mime string) *waE2E.Message {
	return &waE2E.Message{StickerMessage: &waE2E.StickerMessage{
		Mimetype: proto.String(mime), IsAnimated: proto.Bool(true),
	}}
}

func okDownload(data string, calls *int) downloader {
	return func(context.Context, whatsmeow.DownloadableMessage) ([]byte, error) {
		if calls != nil {
			*calls++
		}
		return []byte(data), nil
	}
}

func fakeSlicer(n int, gotExt *string) frameSlicer {
	return func(_ context.Context, _ []byte, ext string) ([][]byte, error) {
		if gotExt != nil {
			*gotExt = ext
		}
		frames := make([][]byte, n)
		for i := range frames {
			frames[i] = []byte{byte('a' + i)}
		}
		return frames, nil
	}
}

func buildWith(msg *waE2E.Message, dl downloader, sl frameSlicer) (inboundMessage, bool) {
	b := testBridge(false, nil)
	b.download, b.slice = dl, sl
	return b.build(context.Background(), msgEvent(msg))
}

func TestBuildStaticImageSingleItem(t *testing.T) {
	msg, ok := buildWith(imageMsg("image/jpeg", 6), okDownload("pixels", nil), nil)
	if !ok || msg.Kind != "image" || len(msg.Media) != 1 {
		t.Fatalf("ok=%t %+v", ok, msg)
	}
	raw, _ := json.Marshal(msg)
	if !strings.Contains(string(raw), `"media":[{"mime":"image/jpeg","data":"cGl4ZWxz"}]`) {
		t.Errorf("json: %s", raw)
	}
}

func TestBuildStaticStickerWithMedia(t *testing.T) {
	m := &waE2E.Message{StickerMessage: &waE2E.StickerMessage{Mimetype: proto.String("image/webp")}}
	msg, ok := buildWith(m, okDownload("x", nil), nil)
	if !ok || len(msg.Media) != 1 || msg.Media[0].Mime != "image/webp" {
		t.Fatalf("ok=%t %+v", ok, msg)
	}
}

func TestBuildSoundStickerWithoutMediaDownload(t *testing.T) {
	embedded := animatedSticker("image/webp")
	embedded.StickerMessage.Audio = &waE2E.StickerMessage_AudioMessage{AudioMessage: &waE2E.AudioMessage{}}
	wrapped := &waE2E.Message{AudioStickerMessage: &waE2E.FutureProofMessage{
		Message: &waE2E.Message{StickerMessage: &waE2E.StickerMessage{}},
	}}
	for _, content := range []*waE2E.Message{embedded, wrapped} {
		calls := 0
		msg, ok := buildWith(content, okDownload("pixels", &calls), nil)
		if !ok || msg.Kind != "sound_sticker" || calls != 0 || len(msg.Media) != 0 {
			t.Fatalf("ok=%t calls=%d payload=%+v", ok, calls, msg)
		}
	}
}

func TestVoiceNoteCarriesOnlyMetadata(t *testing.T) {
	msg, ok := buildWith(&waE2E.Message{AudioMessage: &waE2E.AudioMessage{PTT: proto.Bool(true)}}, func(context.Context, whatsmeow.DownloadableMessage) ([]byte, error) {
		t.Fatal("voice notes must not be downloaded")
		return nil, nil
	}, nil)
	if !ok || msg.Kind != "voice_note" || msg.Text != nil || len(msg.Media) != 0 {
		t.Fatalf("unexpected voice note payload: %+v", msg)
	}
}

func TestBuildAnimatedIsSlicedIntoFrames(t *testing.T) {
	for name, c := range map[string]struct {
		msg *waE2E.Message
		ext string
	}{
		"gif image":          {imageMsg("image/gif", 10), "gif"},
		"whatsapp gif (mp4)": {gifVideo(), "mp4"},
	} {
		var ext string
		msg, ok := buildWith(c.msg, okDownload("bytes", nil), fakeSlicer(3, &ext))
		if !ok || len(msg.Media) != 3 || ext != c.ext {
			t.Fatalf("%s: ok=%t ext=%q %+v", name, ok, ext, msg)
		}
		for _, m := range msg.Media {
			if m.Mime != "image/jpeg" {
				t.Errorf("%s: frame mime %q", name, m.Mime)
			}
		}
	}
}

func TestBuildNoMediaIsForwardedWithoutMedia(t *testing.T) {
	boom := func(context.Context, whatsmeow.DownloadableMessage) ([]byte, error) { return nil, errors.New("boom") }
	huge := func(context.Context, whatsmeow.DownloadableMessage) ([]byte, error) {
		return make([]byte, maxMediaBytes+1), nil
	}
	failingSlicer := func(context.Context, []byte, string) ([][]byte, error) { return nil, errors.New("no ffmpeg") }
	cases := []struct {
		name       string
		msg        *waE2E.Message
		dl         downloader // nil: a counting downloader that must stay unused
		sl         frameSlicer
		noDownload bool
	}{
		{"oversized by FileLength", imageMsg("image/jpeg", maxMediaBytes+1), nil, nil, true},
		{"unsupported mime", imageMsg("image/heic", 10), nil, nil, true},
		{"oversized after download", imageMsg("image/jpeg", 0), huge, nil, false},
		{"download error", imageMsg("image/png", 10), boom, nil, false},
		{"animated webp sticker, slicer fails", animatedSticker("image/webp"), okDownload("x", nil), failingSlicer, false},
		{"animated without slicer", gifVideo(), okDownload("x", nil), nil, false},
		{"slicer failure", gifVideo(), okDownload("x", nil), failingSlicer, false},
		{"slicer returns nothing", imageMsg("image/gif", 3), okDownload("x", nil), fakeSlicer(0, nil), false},
	}
	for _, c := range cases {
		calls := 0
		dl := c.dl
		if dl == nil {
			dl = okDownload("x", &calls)
		}
		msg, ok := buildWith(c.msg, dl, c.sl)
		if !ok || msg.Media != nil {
			t.Errorf("%s: ok=%t media=%v", c.name, ok, msg.Media)
		}
		if c.noDownload && calls != 0 {
			t.Errorf("%s: downloader must not be called", c.name)
		}
		if raw, _ := json.Marshal(msg); strings.Contains(string(raw), `"media"`) {
			t.Errorf("%s: media key present: %s", c.name, raw)
		}
	}
}

func TestVideoWithoutGifPlaybackStaysCaptionOnly(t *testing.T) {
	m := &waE2E.Message{VideoMessage: &waE2E.VideoMessage{Caption: proto.String("v"), Mimetype: proto.String("video/mp4")}}
	calls := 0
	msg, ok := buildWith(m, okDownload("x", &calls), fakeSlicer(3, nil))
	if !ok || msg.Media != nil || calls != 0 {
		t.Errorf("ok=%t media=%v calls=%d", ok, msg.Media, calls)
	}
}

func TestGifVideoWithoutCaptionIsForwarded(t *testing.T) {
	kind, text, ok := extract(gifVideo())
	if !ok || kind != "other" || text != nil {
		t.Errorf("kind=%q text=%v ok=%t", kind, text, ok)
	}
}

func TestBuildEditNeverCarriesMedia(t *testing.T) {
	b := testBridge(false, nil)
	b.download = func(context.Context, whatsmeow.DownloadableMessage) ([]byte, error) {
		t.Error("downloader called for an edit")
		return nil, nil
	}
	e := msgEvent(&waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{
		Key:           &waCommon.MessageKey{ID: proto.String("ORIG")},
		EditedMessage: imageMsg("image/jpeg", 5),
	}})
	e.IsEdit = true
	msg, ok := b.build(context.Background(), e)
	if !ok || msg.Media != nil {
		t.Errorf("ok=%t media=%v", ok, msg.Media)
	}
}

func TestPickFrames(t *testing.T) {
	for n, want := range map[int][]int{0: nil, 1: {0}, 2: {0, 1}, 3: {0, 1, 2}, 4: {0, 2, 3}, 10: {0, 5, 9}, 120: {0, 60, 119}} {
		if got := pickFrames(n); !reflect.DeepEqual(got, want) {
			t.Errorf("pickFrames(%d) = %v want %v", n, got, want)
		}
	}
}

// The injected runner stands in for ffmpeg: it checks the invocation and writes n fake frames.
func TestFFmpegSlicerSelectsFrames(t *testing.T) {
	var gotName string
	var gotArgs []string
	s := &ffmpegSlicer{path: "ffmpeg-x", run: func(_ context.Context, name string, args ...string) error {
		gotName, gotArgs = name, args
		pattern := args[len(args)-1]
		for i := 1; i <= 7; i++ {
			p := strings.Replace(pattern, "%04d", fmt.Sprintf("%04d", i), 1)
			if err := os.WriteFile(p, []byte{byte(i)}, 0o600); err != nil {
				return err
			}
		}
		return nil
	}}
	frames, err := s.slice(context.Background(), []byte("clip"), "gif")
	if err != nil {
		t.Fatal(err)
	}
	if gotName != "ffmpeg-x" || filepath.Ext(gotArgs[5]) != ".gif" {
		t.Errorf("invocation: %s %v", gotName, gotArgs)
	}
	if len(frames) != 3 || frames[0][0] != 1 || frames[1][0] != 4 || frames[2][0] != 7 {
		t.Errorf("frames: %v", frames)
	}
	if _, err := os.Stat(filepath.Dir(gotArgs[5])); !os.IsNotExist(err) {
		t.Error("temp dir not cleaned up")
	}
}

func TestFFmpegSlicerRunnerError(t *testing.T) {
	s := &ffmpegSlicer{path: "ffmpeg", run: func(context.Context, string, ...string) error { return errors.New("boom") }}
	if _, err := s.slice(context.Background(), []byte("x"), "mp4"); err == nil {
		t.Error("expected error")
	}
}

// Real ffmpeg on generated fixtures; skipped without ffmpeg on PATH.
func TestFFmpegSlicerReal(t *testing.T) {
	ff, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg not on PATH")
	}
	dir := t.TempDir()
	gif, mp4 := filepath.Join(dir, "a.gif"), filepath.Join(dir, "a.mp4")
	for _, out := range []string{gif, mp4} {
		args := []string{"-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=10:duration=2"}
		if filepath.Ext(out) == ".mp4" {
			args = append(args, "-pix_fmt", "yuv420p")
		}
		if b, err := exec.Command(ff, append(args, out)...).CombinedOutput(); err != nil {
			t.Fatalf("fixture %s: %v: %s", out, err, b)
		}
	}
	s := newFFmpegSlicer(ff)
	for ext, path := range map[string]string{"gif": gif, "mp4": mp4} {
		data, _ := os.ReadFile(path)
		frames, err := s.slice(context.Background(), data, ext)
		if err != nil {
			t.Fatalf("%s: %v", ext, err)
		}
		if len(frames) != 3 {
			t.Fatalf("%s: %d frames", ext, len(frames))
		}
		for _, f := range frames {
			if len(f) < 3 || f[0] != 0xFF || f[1] != 0xD8 {
				t.Errorf("%s: frame is not a JPEG", ext)
			}
		}
	}
}
