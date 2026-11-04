package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"image/jpeg"

	xdraw "golang.org/x/image/draw"
	"golang.org/x/image/webp"
)

// Animated WebP decoding, in pure Go: ffmpeg cannot decode ANMF files and libwebp's
// anim_dump is not packaged, while golang.org/x/image/webp only decodes still images. We
// parse the RIFF container ourselves (layout per
// https://developers.google.com/speed/webp/docs/riff_container), decode each frame as a
// standalone still, and composite the frames onto a canvas.

const (
	maxCanvasSide    = 4096
	maxAnimFrames    = 300
	frameMaxSide     = 512
	frameJPEGQuality = 80

	vp8xAnimationFlag = 0x02 // VP8X flags byte: Rsv(2) I L E X A R, A = bit 1
	vp8xAlphaFlag     = 0x10 // L = bit 4
	anmfDisposeBit    = 0x01 // ANMF flags byte: Reserved(6) B D; D = bit 0 (1 = dispose to background)
	anmfNoBlendBit    = 0x02 // B = bit 1 (1 = do not blend)
)

var errNotAnimatedWebP = errors.New("webp: not an animated file")

type anmfFrame struct {
	rect    image.Rectangle
	noBlend bool
	dispose bool
	alph    []byte // ALPH chunk payload, nil when absent
	bitmap  []byte // the whole VP8 or VP8L chunk, header included
	isVP8L  bool
}

func u24(b []byte) int { return int(b[0]) | int(b[1])<<8 | int(b[2])<<16 }

// riffChunks splits a chunk sequence into (fourcc, payload) pairs, failing on truncation.
func riffChunks(b []byte, visit func(fourcc string, payload []byte) error) error {
	for len(b) > 0 {
		if len(b) < 8 {
			return errors.New("webp: truncated chunk header")
		}
		size := int(binary.LittleEndian.Uint32(b[4:8]))
		if size < 0 || 8+size > len(b) {
			return errors.New("webp: truncated chunk")
		}
		if err := visit(string(b[:4]), b[8:8+size]); err != nil {
			return err
		}
		next := 8 + size + size&1 // chunks are padded to even size
		if next > len(b) {
			next = len(b) // a missing final pad byte is tolerated
		}
		b = b[next:]
	}
	return nil
}

// parseAnimatedWebP reads the container: canvas size and the frame list (no pixel decoding).
func parseAnimatedWebP(data []byte) (canvas image.Rectangle, frames []anmfFrame, err error) {
	if len(data) < 12 || string(data[:4]) != "RIFF" || string(data[8:12]) != "WEBP" {
		return canvas, nil, errors.New("webp: not a RIFF/WEBP file")
	}
	body := data[12:]
	// The RIFF size may under-report (trailing bytes) but must not exceed the data.
	riffSize := int(binary.LittleEndian.Uint32(data[4:8]))
	if riffSize < 4 || riffSize-4 > len(body) {
		return canvas, nil, errors.New("webp: RIFF size exceeds data")
	}
	body = body[:riffSize-4]

	seenVP8X := false
	err = riffChunks(body, func(fourcc string, p []byte) error {
		switch fourcc {
		case "VP8X":
			if len(p) < 10 {
				return errors.New("webp: short VP8X")
			}
			if p[0]&vp8xAnimationFlag == 0 {
				return errNotAnimatedWebP
			}
			w, h := u24(p[4:7])+1, u24(p[7:10])+1
			if w > maxCanvasSide || h > maxCanvasSide {
				return fmt.Errorf("webp: canvas %dx%d exceeds %d", w, h, maxCanvasSide)
			}
			canvas = image.Rect(0, 0, w, h)
			seenVP8X = true
		case "ANMF":
			if !seenVP8X {
				return errors.New("webp: ANMF before VP8X")
			}
			if len(frames) >= maxAnimFrames {
				return fmt.Errorf("webp: more than %d frames", maxAnimFrames)
			}
			f, err := parseANMF(p, canvas)
			if err != nil {
				return err
			}
			frames = append(frames, f)
		}
		return nil // ANIM (background colour: we always use transparent) and unknown chunks
	})
	if err != nil {
		return canvas, nil, err
	}
	if !seenVP8X {
		return canvas, nil, errNotAnimatedWebP
	}
	if len(frames) == 0 {
		return canvas, nil, errors.New("webp: no frames")
	}
	return canvas, frames, nil
}

func parseANMF(p []byte, canvas image.Rectangle) (f anmfFrame, err error) {
	if len(p) < 16 {
		return f, errors.New("webp: short ANMF")
	}
	x, y := u24(p[0:3])*2, u24(p[3:6])*2
	w, h := u24(p[6:9])+1, u24(p[9:12])+1
	f.rect = image.Rect(x, y, x+w, y+h)
	if !f.rect.In(canvas) {
		return f, fmt.Errorf("webp: frame %v outside canvas %v", f.rect, canvas)
	}
	f.dispose = p[15]&anmfDisposeBit != 0
	f.noBlend = p[15]&anmfNoBlendBit != 0

	err = riffChunks(p[16:], func(fourcc string, payload []byte) error {
		switch fourcc {
		case "ALPH":
			f.alph = payload
		case "VP8 ", "VP8L":
			if f.bitmap != nil {
				return errors.New("webp: frame with two bitstreams")
			}
			f.isVP8L = fourcc == "VP8L"
			f.bitmap = chunk(fourcc, payload)
		}
		return nil
	})
	if err == nil && f.bitmap == nil {
		err = errors.New("webp: frame without bitstream")
	}
	return f, err
}

func chunk(fourcc string, payload []byte) []byte {
	b := make([]byte, 0, 8+len(payload)+1)
	b = append(b, fourcc...)
	b = binary.LittleEndian.AppendUint32(b, uint32(len(payload)))
	b = append(b, payload...)
	if len(payload)&1 == 1 {
		b = append(b, 0)
	}
	return b
}

// standalone wraps one frame back into a still WebP file x/image/webp can decode.
func (f anmfFrame) standalone() []byte {
	var body []byte
	switch {
	case f.alph != nil && !f.isVP8L:
		vp8x := make([]byte, 10)
		vp8x[0] = vp8xAlphaFlag
		w, h := f.rect.Dx()-1, f.rect.Dy()-1
		copy(vp8x[4:], []byte{byte(w), byte(w >> 8), byte(w >> 16)})
		copy(vp8x[7:], []byte{byte(h), byte(h >> 8), byte(h >> 16)})
		body = append(chunk("VP8X", vp8x), chunk("ALPH", f.alph)...)
		body = append(body, f.bitmap...)
	default:
		body = f.bitmap
	}
	out := make([]byte, 0, 12+len(body))
	out = append(out, "RIFF"...)
	out = binary.LittleEndian.AppendUint32(out, uint32(4+len(body)))
	out = append(out, "WEBP"...)
	return append(out, body...)
}

// compositeWebP renders the animation frame by frame onto an RGBA canvas (transparent
// background) and calls emit with the canvas after each picked frame (first/middle/last, or
// all when there are at most maxFrames). The canvas is reused: emit must copy what it keeps.
// Compositing stops at the last picked frame.
func compositeWebP(ctx context.Context, data []byte, emit func(index int, canvas *image.RGBA) error) error {
	bounds, frames, err := parseAnimatedWebP(data)
	if err != nil {
		return err
	}
	picked := map[int]bool{}
	last := 0
	for _, i := range pickFrames(len(frames)) {
		picked[i] = true
		last = i
	}

	canvas := image.NewRGBA(bounds)
	for i, f := range frames[:last+1] {
		if err := ctx.Err(); err != nil {
			return err
		}
		img, err := webp.Decode(bytes.NewReader(f.standalone()))
		if err != nil {
			return fmt.Errorf("webp: frame %d: %w", i, err)
		}
		if img.Bounds().Dx() != f.rect.Dx() || img.Bounds().Dy() != f.rect.Dy() {
			return fmt.Errorf("webp: frame %d is %v, ANMF says %v", i, img.Bounds().Size(), f.rect.Size())
		}
		op := draw.Over
		if f.noBlend {
			op = draw.Src
		}
		draw.Draw(canvas, f.rect, img, img.Bounds().Min, op)
		if picked[i] {
			if err := emit(i, canvas); err != nil {
				return err
			}
		}
		if f.dispose {
			draw.Draw(canvas, f.rect, image.Transparent, image.Point{}, draw.Src)
		}
	}
	return nil
}

// jpegFrame flattens a (possibly transparent) canvas onto white, shrinks it to fit
// frameMaxSide and encodes it as JPEG.
func jpegFrame(canvas *image.RGBA) ([]byte, error) {
	b := canvas.Bounds()
	w, h := b.Dx(), b.Dy()
	if m := max(w, h); m > frameMaxSide {
		w, h = max(1, w*frameMaxSide/m), max(1, h*frameMaxSide/m)
	}
	flat := image.NewRGBA(image.Rect(0, 0, w, h))
	draw.Draw(flat, flat.Bounds(), image.NewUniform(color.White), image.Point{}, draw.Src)
	xdraw.CatmullRom.Scale(flat, flat.Bounds(), canvas, b, xdraw.Over, nil)

	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, flat, &jpeg.Options{Quality: frameJPEGQuality}); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// webpFrames is the frameSlicer for animated WebP: up to maxFrames composited stills as JPEG.
// A decoder panic on hostile input must not take the bridge down, so it becomes an error.
func webpFrames(ctx context.Context, data []byte, _ string) (frames [][]byte, err error) {
	defer func() {
		if r := recover(); r != nil {
			frames, err = nil, fmt.Errorf("webp: decoder panic: %v", r)
		}
	}()
	ctx, cancel := context.WithTimeout(ctx, frameTimeout)
	defer cancel()
	err = compositeWebP(ctx, data, func(_ int, canvas *image.RGBA) error {
		jpg, err := jpegFrame(canvas)
		if err != nil {
			return err
		}
		frames = append(frames, jpg)
		return nil
	})
	if err != nil {
		return nil, err
	}
	return frames, nil
}
