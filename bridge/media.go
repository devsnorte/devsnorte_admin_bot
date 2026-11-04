package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
)

const (
	// maxMediaBytes caps raw media downloaded from WhatsApp (5 MiB; base64 makes it ~6.7 MiB).
	maxMediaBytes = 5 << 20
	// maxFrames is how many frames of an animated sticker/GIF are forwarded.
	maxFrames = 3
	// maxDecodedFrames bounds ffmpeg's work: at 4 fps this covers 30 s of a clip.
	maxDecodedFrames = 120
	frameTimeout     = 20 * time.Second
)

// Mimes forwarded as-is (static images) and mimes sliced into frames (animated).
var (
	staticMimes = map[string]bool{"image/jpeg": true, "image/png": true, "image/webp": true}
	// Animated WebP goes through webpanim.go (pure Go): ffmpeg 8.1.1 cannot decode it ("image
	// data not found" on any ANMF file, verified with img2webp and gif2webp output).
	animatedExts  = map[string]string{"image/gif": "gif", "image/webp": "webp", "video/mp4": "mp4"}
	frameMimeType = "image/jpeg"
)

// downloader fetches and decrypts a media message (whatsmeow's Client.Download).
type downloader func(context.Context, whatsmeow.DownloadableMessage) ([]byte, error)

// frameSlicer turns animated media (gif, webp, mp4 bytes) into still images.
type frameSlicer func(ctx context.Context, data []byte, ext string) ([][]byte, error)

// inboundMedia is one item of the optional "media" list of the Bridge -> Phoenix payload.
type inboundMedia struct {
	Mime string `json:"mime"`
	Data string `json:"data"` // base64 (std)
}

func encodeMedia(mime string, data []byte) inboundMedia {
	return inboundMedia{Mime: mime, Data: base64.StdEncoding.EncodeToString(data)}
}

// fetchMedia downloads what m carries that can be moderated visually: a static image or
// sticker (forwarded as is), or an animated sticker, GIF image or WhatsApp "GIF" (a looping
// mp4), which is sliced into up to maxFrames stills. It returns nil, never an error, when
// there is nothing to attach or the media is unusable: the message is still forwarded without
// it, so a failure here can never drop a message from moderation.
func fetchMedia(ctx context.Context, id string, m *waE2E.Message, dl downloader, slice frameSlicer) []inboundMedia {
	var (
		dm     whatsmeow.DownloadableMessage
		mime   string
		length uint64
		anim   bool
	)
	switch {
	case m.GetImageMessage() != nil:
		img := m.GetImageMessage()
		dm, mime, length = img, img.GetMimetype(), img.GetFileLength()
		anim = mime == "image/gif"
	case m.GetStickerMessage() != nil:
		st := m.GetStickerMessage()
		dm, mime, length, anim = st, st.GetMimetype(), st.GetFileLength(), st.GetIsAnimated()
	case m.GetVideoMessage().GetGifPlayback():
		v := m.GetVideoMessage()
		dm, mime, length, anim = v, v.GetMimetype(), v.GetFileLength(), true
	default:
		return nil
	}
	if dl == nil {
		return nil
	}
	ext, sliceable := animatedExts[mime]
	if (anim && !sliceable) || (!anim && !staticMimes[mime]) {
		log.Printf("media %s: unsupported mime %q (animated=%t), forwarding without media", id, mime, anim)
		return nil
	}
	if length > maxMediaBytes {
		log.Printf("media %s: %d bytes exceeds cap, forwarding without media", id, length)
		return nil
	}
	data, err := dl(ctx, dm)
	if err != nil {
		log.Printf("media %s: download failed: %v, forwarding without media", id, err)
		return nil
	}
	if len(data) == 0 || len(data) > maxMediaBytes {
		log.Printf("media %s: downloaded %d bytes, forwarding without media", id, len(data))
		return nil
	}
	if !anim {
		return []inboundMedia{encodeMedia(mime, data)}
	}
	if slice == nil {
		return nil
	}
	frames, err := slice(ctx, data, ext)
	if err != nil || len(frames) == 0 {
		log.Printf("media %s: frame extraction failed: %v, forwarding without media", id, err)
		return nil
	}
	out := make([]inboundMedia, len(frames))
	for i, f := range frames {
		out[i] = encodeMedia(frameMimeType, f)
	}
	return out
}

// pickFrames selects up to maxFrames of n frame indexes spread over the clip: first, middle, last.
func pickFrames(n int) []int {
	switch {
	case n <= 0:
		return nil
	case n <= maxFrames:
		idx := make([]int, n)
		for i := range idx {
			idx[i] = i
		}
		return idx
	default:
		return []int{0, n / 2, n - 1}
	}
}

// ffmpegSlicer runs an external ffmpeg (never through a shell). run is injectable for tests.
type ffmpegSlicer struct {
	path string
	run  func(ctx context.Context, name string, args ...string) error
}

func newFFmpegSlicer(path string) *ffmpegSlicer {
	return &ffmpegSlicer{path: path, run: func(ctx context.Context, name string, args ...string) error {
		out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
		if err != nil {
			return fmt.Errorf("%w: %.300s", err, out)
		}
		return nil
	}}
}

// slice decodes the clip at 4 fps (at most maxDecodedFrames), scaled to fit 512x512, as JPEGs
// in a temp dir, then returns the picked frames. ponytail: a clip longer than 30 s is sampled
// only over its first 30 s; add a probe for the real duration if that ever matters.
func (s *ffmpegSlicer) slice(ctx context.Context, data []byte, ext string) ([][]byte, error) {
	dir, err := os.MkdirTemp("", "wa-frames-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)

	in := filepath.Join(dir, "in."+ext)
	if err := os.WriteFile(in, data, 0o600); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, frameTimeout)
	defer cancel()
	err = s.run(ctx, s.path, "-hide_banner", "-loglevel", "error", "-y", "-i", in,
		"-vf", "fps=4,scale=w=512:h=512:force_original_aspect_ratio=decrease",
		"-frames:v", fmt.Sprint(maxDecodedFrames), "-q:v", "4",
		filepath.Join(dir, "f%04d.jpg"))
	if err != nil {
		return nil, err
	}
	files, err := filepath.Glob(filepath.Join(dir, "f*.jpg"))
	if err != nil {
		return nil, err
	}
	sort.Strings(files)
	var frames [][]byte
	for _, i := range pickFrames(len(files)) {
		b, err := os.ReadFile(files[i])
		if err != nil {
			return nil, err
		}
		frames = append(frames, b)
	}
	return frames, nil
}
