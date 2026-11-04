package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"math/rand"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Fixtures in testdata/ were made with img2webp from the PNG frames next to them:
//
//	opaque.webp   8 opaque lossless frames; frames 2..8 are 32x4 sub-rectangles at y=18
//	opaque3.webp  the first 3 of those
//	alpha.webp    3 frames with transparency: dispose-to-background, no blend
func fixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", name))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func loadPNG(t *testing.T, name string) *image.NRGBA {
	t.Helper()
	f, err := os.Open(filepath.Join("testdata", name))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	img, err := png.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	out := image.NewNRGBA(img.Bounds())
	for y := 0; y < img.Bounds().Dy(); y++ {
		for x := 0; x < img.Bounds().Dx(); x++ {
			out.Set(x, y, img.At(x, y))
		}
	}
	return out
}

type emitted struct {
	index  int
	canvas *image.RGBA
}

func composite(t *testing.T, data []byte) []emitted {
	t.Helper()
	got, err := tryComposite(data)
	if err != nil {
		t.Fatal(err)
	}
	return got
}

func tryComposite(data []byte) (out []emitted, err error) {
	err = compositeWebP(context.Background(), data, func(i int, c *image.RGBA) error {
		cp := image.NewRGBA(c.Bounds())
		copy(cp.Pix, c.Pix)
		out = append(out, emitted{i, cp})
		return nil
	})
	return out, err
}

// sameImage compares RGBA canvas pixels with an expected PNG. Fully transparent pixels match
// whatever their colour.
func sameImage(t *testing.T, label string, got *image.RGBA, want *image.NRGBA) {
	t.Helper()
	if got.Bounds() != want.Bounds() {
		t.Fatalf("%s: bounds %v want %v", label, got.Bounds(), want.Bounds())
	}
	for y := 0; y < want.Bounds().Dy(); y++ {
		for x := 0; x < want.Bounds().Dx(); x++ {
			g := got.RGBAAt(x, y)
			w := color.RGBAModel.Convert(want.NRGBAAt(x, y)).(color.RGBA)
			if g != w && !(g.A == 0 && w.A == 0) {
				t.Fatalf("%s: pixel (%d,%d) = %v want %v", label, x, y, g, w)
			}
		}
	}
}

func TestParseAnimatedWebPSubRectangleFrames(t *testing.T) {
	canvas, frames, err := parseAnimatedWebP(fixture(t, "opaque3.webp"))
	if err != nil {
		t.Fatal(err)
	}
	if canvas != image.Rect(0, 0, 32, 24) || len(frames) != 3 {
		t.Fatalf("canvas %v, %d frames", canvas, len(frames))
	}
	if frames[0].rect != canvas {
		t.Errorf("frame 1 rect %v", frames[0].rect)
	}
	if frames[1].rect != image.Rect(0, 18, 32, 22) || frames[1].noBlend || frames[1].dispose {
		t.Errorf("frame 2: %+v", frames[1])
	}
}

func TestCompositeKeepsPixelsTheLaterFrameDoesNotCover(t *testing.T) {
	got := composite(t, fixture(t, "opaque3.webp"))
	if len(got) != 3 {
		t.Fatalf("%d frames", len(got))
	}
	first := loadPNG(t, "opaque_1.png")
	for i, e := range got {
		if e.canvas.Bounds() != image.Rect(0, 0, 32, 24) {
			t.Errorf("frame %d bounds %v", i, e.canvas.Bounds())
		}
		sameImage(t, "opaque3 frame "+string(rune('1'+i)), e.canvas, loadPNG(t, "opaque_"+string(rune('1'+i))+".png"))
	}
	// Frame 2 only rewrites rows 18..21; row 0 must still be frame 1's.
	for x := 0; x < 32; x++ {
		want := color.RGBAModel.Convert(first.NRGBAAt(x, 0)).(color.RGBA)
		if got[1].canvas.RGBAAt(x, 0) != want {
			t.Fatalf("pixel (%d,0) of frame 1 was lost in frame 2", x)
		}
	}
}

func TestCompositeSamplesFirstMiddleLast(t *testing.T) {
	got := composite(t, fixture(t, "opaque.webp"))
	if len(got) != 3 || got[0].index != 0 || got[1].index != 4 || got[2].index != 7 {
		t.Fatalf("picked %+v", got)
	}
	for _, e := range got {
		sameImage(t, "opaque frame", e.canvas, loadPNG(t, "opaque_"+string(rune('1'+e.index))+".png"))
	}
}

func TestCompositeAlphaAndDisposal(t *testing.T) {
	got := composite(t, fixture(t, "alpha.webp"))
	if len(got) != 3 {
		t.Fatalf("%d frames", len(got))
	}
	for i, e := range got {
		sameImage(t, "alpha frame "+string(rune('1'+i)), e.canvas, loadPNG(t, "alpha_"+string(rune('1'+i))+".png"))
	}
	// Frame 1 is disposed to background after use: frame 2 must not still show its red box.
	if got[1].canvas.RGBAAt(2, 2).A != 0 {
		t.Error("frame 1 was not disposed before frame 2")
	}
}

// Rebuild a container from a fixture's frames with chosen flags to exercise dispose/blend.
func rebuild(t *testing.T, src []byte, order []int, flags func(i int) byte) []byte {
	t.Helper()
	canvas, frames, err := parseAnimatedWebP(src)
	if err != nil {
		t.Fatal(err)
	}
	var body []byte
	vp8x := make([]byte, 10)
	vp8x[0] = vp8xAnimationFlag | vp8xAlphaFlag
	copy(vp8x[4:], []byte{byte(canvas.Dx() - 1), 0, 0, byte(canvas.Dy() - 1), 0, 0})
	body = append(body, chunk("VP8X", vp8x)...)
	body = append(body, chunk("ANIM", make([]byte, 6))...)
	for i, idx := range order {
		f := frames[idx]
		p := make([]byte, 16)
		x, y := f.rect.Min.X/2, f.rect.Min.Y/2
		copy(p[0:], []byte{byte(x), byte(x >> 8), byte(x >> 16), byte(y), byte(y >> 8), byte(y >> 16)})
		w, h := f.rect.Dx()-1, f.rect.Dy()-1
		copy(p[6:], []byte{byte(w), byte(w >> 8), byte(w >> 16), byte(h), byte(h >> 8), byte(h >> 16)})
		p[15] = flags(i)
		if f.alph != nil {
			p = append(p, chunk("ALPH", f.alph)...)
		}
		p = append(p, f.bitmap...)
		body = append(body, chunk("ANMF", p)...)
	}
	out := append([]byte("RIFF"), 0, 0, 0, 0)
	out = append(out, "WEBP"...)
	out = append(out, body...)
	binary.LittleEndian.PutUint32(out[4:8], uint32(len(out)-8))
	return out
}

func repeat(v, n int) []int {
	out := make([]int, n)
	for i := range out {
		out[i] = v
	}
	return out
}

// Frame 0 of alpha.webp has a half-transparent green box at (10..18, 4..12). Drawn twice on
// top of itself, alpha-blending makes it more opaque; "do not blend" just replaces it.
func TestBlendFlagControlsHowTranslucentPixelsCombine(t *testing.T) {
	src := fixture(t, "alpha.webp")
	twice := func(flags byte) uint8 {
		got := composite(t, rebuild(t, src, []int{0, 0}, func(int) byte { return flags }))
		return got[1].canvas.RGBAAt(12, 6).A
	}
	once := composite(t, rebuild(t, src, []int{0}, func(int) byte { return 0 }))[0].canvas.RGBAAt(12, 6).A
	if once < 120 || once > 136 {
		t.Fatalf("fixture pixel alpha %d, want ~128", once)
	}
	if blended := twice(0); blended < 180 {
		t.Errorf("alpha-blend twice: alpha %d, want it to grow", blended)
	}
	if replaced := twice(anmfNoBlendBit); replaced != once {
		t.Errorf("no-blend twice: alpha %d, want %d", replaced, once)
	}
}

func TestANMFFlagBits(t *testing.T) {
	src := fixture(t, "alpha.webp")
	for flags, want := range map[byte][2]bool{ // {noBlend, dispose}
		0x00: {false, false},
		0x01: {false, true},
		0x02: {true, false},
		0x03: {true, true},
		0xFC: {false, false}, // reserved bits are ignored
	} {
		_, frames, err := parseAnimatedWebP(rebuild(t, src, []int{0}, func(int) byte { return flags }))
		if err != nil {
			t.Fatal(err)
		}
		if got := [2]bool{frames[0].noBlend, frames[0].dispose}; got != want {
			t.Errorf("flags %#x: {noBlend, dispose} = %v want %v", flags, got, want)
		}
	}
}

func TestCompositeDisposeToBackgroundFlag(t *testing.T) {
	src := fixture(t, "alpha.webp")
	// Frame 0 (red box) disposed after display: frame 1 shows only blue.
	got := composite(t, rebuild(t, src, []int{0, 1}, func(i int) byte {
		if i == 0 {
			return anmfDisposeBit
		}
		return 0
	}))
	if got[0].canvas.RGBAAt(2, 2).A == 0 {
		t.Error("frame 0 must be visible when emitted (disposal happens after)")
	}
	if got[1].canvas.RGBAAt(2, 2).A != 0 || got[1].canvas.RGBAAt(22, 16).A == 0 {
		t.Error("frame 0 should be cleared before frame 1")
	}
}

func TestWebpFramesEncodesJPEGsFlattenedOnWhite(t *testing.T) {
	frames, err := webpFrames(context.Background(), fixture(t, "alpha.webp"), "webp")
	if err != nil || len(frames) != 3 {
		t.Fatalf("err=%v frames=%d", err, len(frames))
	}
	img, err := jpeg.Decode(bytes.NewReader(frames[0]))
	if err != nil {
		t.Fatal(err)
	}
	if img.Bounds().Size() != image.Pt(32, 24) {
		t.Errorf("size %v", img.Bounds().Size())
	}
	// A transparent pixel becomes white, the red box stays reddish.
	r, g, b, _ := img.At(30, 2).RGBA()
	if r>>8 < 240 || g>>8 < 240 || b>>8 < 240 {
		t.Errorf("transparent pixel not white: %d %d %d", r>>8, g>>8, b>>8)
	}
	r, g, _, _ = img.At(3, 3).RGBA()
	if r>>8 < 200 || g>>8 > 80 {
		t.Errorf("red box lost: %d %d", r>>8, g>>8)
	}
}

func TestJPEGFrameScalesDownToMax512(t *testing.T) {
	jpg, err := jpegFrame(image.NewRGBA(image.Rect(0, 0, 1024, 256)))
	if err != nil {
		t.Fatal(err)
	}
	img, _ := jpeg.Decode(bytes.NewReader(jpg))
	if img.Bounds().Size() != image.Pt(512, 128) {
		t.Errorf("size %v", img.Bounds().Size())
	}
}

func TestMalformedWebPReturnsErrorsWithoutPanicking(t *testing.T) {
	good := fixture(t, "alpha.webp")

	// Every truncation of a valid file.
	for n := 0; n < len(good); n++ {
		if _, err := webpFrames(context.Background(), good[:n], "webp"); err == nil {
			t.Fatalf("truncated to %d bytes: no error", n)
		}
	}

	// Random byte corruption: any outcome but a panic (webpFrames recovers, so also check the
	// inner path directly).
	rng := rand.New(rand.NewSource(1))
	for i := 0; i < 500; i++ {
		bad := append([]byte(nil), good...)
		for j := 0; j < 1+rng.Intn(4); j++ {
			bad[rng.Intn(len(bad))] = byte(rng.Intn(256))
		}
		_, _ = tryComposite(bad) // must not panic
	}

	canvasTooBig := append([]byte(nil), good...)
	copy(canvasTooBig[24:], []byte{0x87, 0x13, 0x00}) // canvas width 4999+1
	outside := append([]byte(nil), good...)
	outside[52+2] = 0xFF // first ANMF payload starts at 52 (12 RIFF + 18 VP8X + 14 ANIM + 8): X offset far beyond the canvas

	for name, data := range map[string][]byte{
		"empty":           nil,
		"garbage":         []byte("not a webp at all, just text"),
		"riff size lies":  append([]byte("RIFF\xff\xff\xff\x7fWEBP"), good[12:]...),
		"canvas too big":  canvasTooBig,
		"frame outside":   outside,
		"png header only": {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a},
	} {
		if _, err := webpFrames(context.Background(), data, "webp"); err == nil {
			t.Errorf("%s: expected an error", name)
		}
	}
}

func TestStillWebPIsNotAnimated(t *testing.T) {
	_, frames, err := parseAnimatedWebP(fixture(t, "opaque3.webp"))
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := parseAnimatedWebP(frames[0].standalone()); err == nil {
		t.Error("a still WebP must not parse as animated")
	}
}

func TestTooManyFramesIsRejected(t *testing.T) {
	src := fixture(t, "opaque3.webp")
	if _, err := tryComposite(rebuild(t, src, repeat(0, maxAnimFrames+1), func(int) byte { return 0 })); err == nil ||
		!strings.Contains(err.Error(), "frames") {
		t.Errorf("err = %v", err)
	}
	if _, err := tryComposite(rebuild(t, src, repeat(0, maxAnimFrames), func(int) byte { return 0 })); err != nil {
		t.Errorf("exactly %d frames must work: %v", maxAnimFrames, err)
	}
}

func TestAnimatedWebPStickerGoesThroughFetchMedia(t *testing.T) {
	data := fixture(t, "alpha.webp")
	msg := animatedSticker("image/webp")
	dl := okDownload(string(data), nil)
	got := fetchMedia(context.Background(), "ID", msg, dl, webpFrames)
	if len(got) != 3 || got[0].Mime != "image/jpeg" {
		t.Fatalf("media: %+v", got)
	}
}

// alpha_lossy.webp has the same frames as alpha.webp but VP8 + ALPH instead of VP8L: this
// exercises the VP8X wrapper built for frames with a separate alpha chunk.
func TestCompositeLossyFramesWithALPH(t *testing.T) {
	data := fixture(t, "alpha_lossy.webp")
	_, frames, err := parseAnimatedWebP(data)
	if err != nil {
		t.Fatal(err)
	}
	if frames[0].alph == nil || frames[0].isVP8L {
		t.Fatalf("fixture has no VP8+ALPH frame: %+v", frames[0])
	}
	got := composite(t, data)
	if len(got) != 3 || got[0].canvas.Bounds() != image.Rect(0, 0, 32, 24) {
		t.Fatalf("frames: %d", len(got))
	}
	if a := got[0].canvas.RGBAAt(12, 6).A; a < 100 || a > 156 {
		t.Errorf("half-transparent pixel alpha %d", a)
	}
	if got[0].canvas.RGBAAt(30, 20).A != 0 || got[0].canvas.RGBAAt(3, 3).A != 255 {
		t.Error("transparent/opaque areas wrong")
	}
}
