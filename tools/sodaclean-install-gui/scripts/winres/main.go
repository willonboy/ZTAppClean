// Author: by zt

// Command winres generates a Windows COFF resource object (.syso) with an
// embedded application icon. It uses only the standard library so the
// Windows GUI build does not need windres or the mygo CLI tool.
package main

import (
	"bytes"
	"encoding/binary"
	"flag"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"os"
	"slices"
)

var iconSizes = []int{16, 24, 32, 48, 64, 128, 256}

func main() {
	iconPath := flag.String("icon", "", "path to a square PNG icon")
	outPath := flag.String("out", "", "output .syso path")
	arch := flag.String("arch", "amd64", "Windows architecture (amd64, arm64, 386)")
	flag.Parse()
	if *iconPath == "" || *outPath == "" {
		fmt.Fprintln(os.Stderr, "usage: winres -icon <icon.png> -out <rsrc.syso> [-arch amd64]")
		os.Exit(2)
	}
	src, err := os.ReadFile(*iconPath)
	if err != nil {
		fatal(err)
	}
	images, err := renderIcon(src)
	if err != nil {
		fatal(err)
	}
	syso, err := buildSyso(images, *arch)
	if err != nil {
		fatal(err)
	}
	if err := os.WriteFile(*outPath, syso, 0o644); err != nil {
		fatal(err)
	}
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "winres:", err)
	os.Exit(1)
}

func renderIcon(src []byte) ([][]byte, error) {
	img, err := png.Decode(bytes.NewReader(src))
	if err != nil {
		return nil, fmt.Errorf("decode icon: %w", err)
	}
	b := img.Bounds()
	if b.Dx() != b.Dy() {
		return nil, fmt.Errorf("icon must be square, got %dx%d", b.Dx(), b.Dy())
	}
	images := make([][]byte, len(iconSizes))
	for i, size := range iconSizes {
		var out bytes.Buffer
		if err := png.Encode(&out, resize(img, size)); err != nil {
			return nil, err
		}
		images[i] = out.Bytes()
	}
	return images, nil
}

// resize scales src to size x size with an alpha-weighted box filter, which
// keeps transparent corners from darkening the edges.
func resize(src image.Image, size int) *image.NRGBA {
	b := src.Bounds()
	w, h := b.Dx(), b.Dy()
	dst := image.NewNRGBA(image.Rect(0, 0, size, size))
	if w == 0 || h == 0 {
		return dst
	}
	flat := image.NewNRGBA(image.Rect(0, 0, w, h))
	draw.Draw(flat, flat.Bounds(), src, b.Min, draw.Src)
	sx, sy := float64(w)/float64(size), float64(h)/float64(size)
	for y := 0; y < size; y++ {
		y0, y1 := float64(y)*sy, float64(y+1)*sy
		for x := 0; x < size; x++ {
			x0, x1 := float64(x)*sx, float64(x+1)*sx
			var r, g, bl, a, total float64
			for py := int(y0); py < int(y1+1) && py < h; py++ {
				if py < 0 {
					continue
				}
				oy := min(float64(py+1), y1) - max(float64(py), y0)
				if oy <= 0 {
					continue
				}
				for px := int(x0); px < int(x1+1) && px < w; px++ {
					if px < 0 {
						continue
					}
					ox := min(float64(px+1), x1) - max(float64(px), x0)
					if ox <= 0 {
						continue
					}
					weight := ox * oy
					i := flat.PixOffset(px, py)
					alpha := float64(flat.Pix[i+3])
					r += float64(flat.Pix[i]) * alpha * weight
					g += float64(flat.Pix[i+1]) * alpha * weight
					bl += float64(flat.Pix[i+2]) * alpha * weight
					a += alpha * weight
					total += weight
				}
			}
			if total == 0 || a == 0 {
				continue
			}
			alpha := a / total
			dst.SetNRGBA(x, y, color.NRGBA{
				R: uint8(r/a + 0.5),
				G: uint8(g/a + 0.5),
				B: uint8(bl/a + 0.5),
				A: uint8(alpha + 0.5),
			})
		}
	}
	return dst
}

// buildSyso writes a COFF object with RT_ICON and RT_GROUP_ICON resources.
// The resource layout follows the PE resource tree: type, id, language.
func buildSyso(images [][]byte, arch string) ([]byte, error) {
	archInfo, ok := map[string]struct{ machine, relocation uint16 }{
		"amd64": {0x8664, 0x0003}, // IMAGE_REL_AMD64_ADDR32NB
		"arm64": {0xAA64, 0x0002}, // IMAGE_REL_ARM64_ADDR32NB
		"386":   {0x014C, 0x0007}, // IMAGE_REL_I386_DIR32NB
	}[arch]
	if !ok {
		return nil, fmt.Errorf("unsupported architecture %q", arch)
	}
	const (
		rtIcon      = 3
		rtGroupIcon = 14
		langID      = 0x0409 // en-US
	)
	var group bytes.Buffer
	_ = binary.Write(&group, binary.LittleEndian, [3]uint16{0, 1, uint16(len(images))})
	icons := make(map[uint16][]byte, len(images))
	for i, img := range images {
		id := uint16(i + 1)
		icons[id] = img
		dim := byte(iconSizes[i])
		if iconSizes[i] >= 256 {
			dim = 0
		}
		group.Write([]byte{dim, dim, 0, 0})
		_ = binary.Write(&group, binary.LittleEndian, [2]uint16{1, 32})
		_ = binary.Write(&group, binary.LittleEndian, uint32(len(img)))
		_ = binary.Write(&group, binary.LittleEndian, id)
	}
	res := map[uint16]map[uint16][]byte{
		rtIcon:      icons,
		rtGroupIcon: {1: group.Bytes()},
	}

	types := sortedKeys(res)
	dirSize := func(n int) int { return 16 + 8*n }
	size := dirSize(len(types))
	for _, t := range types {
		size += dirSize(len(res[t])) + len(res[t])*dirSize(1)
	}
	entriesAt := size
	count := 0
	for _, t := range types {
		count += len(res[t])
	}
	dataAt := entriesAt + 16*count

	raw := make([]byte, dataAt)
	le := binary.LittleEndian
	dir := func(at, n int) {
		le.PutUint16(raw[at+14:], uint16(n)) // NumberOfIdEntries
	}
	var relocs []uint32
	var data bytes.Buffer
	dir(0, len(types))
	next := dirSize(len(types))
	entry := entriesAt
	for i, t := range types {
		le.PutUint32(raw[16+8*i:], uint32(t))
		le.PutUint32(raw[16+8*i+4:], uint32(next)|0x80000000)
		ids := sortedKeys(res[t])
		idDir := next
		dir(idDir, len(ids))
		next += dirSize(len(ids))
		for j, id := range ids {
			le.PutUint32(raw[idDir+16+8*j:], uint32(id))
			le.PutUint32(raw[idDir+16+8*j+4:], uint32(next)|0x80000000)
			dir(next, 1)
			le.PutUint32(raw[next+16:], langID)
			le.PutUint32(raw[next+20:], uint32(entry))
			next += dirSize(1)

			for data.Len()%8 != 0 {
				data.WriteByte(0)
			}
			le.PutUint32(raw[entry:], uint32(dataAt+data.Len())) // OffsetToData
			le.PutUint32(raw[entry+4:], uint32(len(res[t][id])))
			relocs = append(relocs, uint32(entry))
			entry += 16
			data.Write(res[t][id])
		}
	}
	raw = append(raw, data.Bytes()...)
	for len(raw)%4 != 0 {
		raw = append(raw, 0)
	}

	var out bytes.Buffer
	const headerSize, sectionHeaderSize = 20, 40
	rawAt := headerSize + sectionHeaderSize
	relocAt := rawAt + len(raw)
	symbolsAt := relocAt + 10*len(relocs)
	_ = binary.Write(&out, le, struct {
		Machine, Sections                   uint16
		Time, Symbols, SymbolCount          uint32
		OptionalHeaderSize, Characteristics uint16
	}{archInfo.machine, 1, 0, uint32(symbolsAt), 1, 0, 0})
	_ = binary.Write(&out, le, struct {
		Name                                        [8]byte
		VirtualSize, VirtualAddress, RawSize, RawAt uint32
		RelocAt, LineNumbersAt                      uint32
		Relocs, LineNumbers                         uint16
		Characteristics                             uint32
	}{[8]byte{'.', 'r', 's', 'r', 'c'}, 0, 0, uint32(len(raw)), uint32(rawAt), uint32(relocAt), 0, uint16(len(relocs)), 0, 0x40000040})
	out.Write(raw)
	for _, r := range relocs {
		_ = binary.Write(&out, le, r)         // VirtualAddress
		_ = binary.Write(&out, le, uint32(0)) // symbol 0: the section
		_ = binary.Write(&out, le, archInfo.relocation)
	}
	// The section symbol, then an empty string table.
	out.Write([]byte{'.', 'r', 's', 'r', 'c', 0, 0, 0})
	_ = binary.Write(&out, le, uint32(0)) // Value
	_ = binary.Write(&out, le, uint16(1)) // SectionNumber
	_ = binary.Write(&out, le, uint16(0)) // Type
	out.Write([]byte{3, 0})               // IMAGE_SYM_CLASS_STATIC, no aux symbols
	_ = binary.Write(&out, le, uint32(4))
	return out.Bytes(), nil
}

func sortedKeys[V any](m map[uint16]V) []uint16 {
	keys := make([]uint16, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	return keys
}
