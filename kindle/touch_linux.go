package main

import (
	"context"
	"encoding/binary"
	"errors"
	"image"
	"io"
	"os"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"
)

type Tap struct{ From, To image.Point }

type absInfo struct{ Value, Min, Max, Fuzz, Flat, Resolution int32 }

const (
	evSyn       = 0
	evKey       = 1
	evAbs       = 3
	btnTouch    = 330
	absX        = 0
	absY        = 1
	absSlot     = 47
	absMtX      = 53
	absMtY      = 54
	absTracking = 57
)

func axis(fd uintptr, code uintptr) (absInfo, bool) {
	var a absInfo
	const getAbs = 0x80184540
	_, _, err := syscall.Syscall(syscall.SYS_IOCTL, fd, getAbs+code, uintptr(unsafe.Pointer(&a)))
	return a, err == 0
}

func openTouch(path string) (*os.File, absInfo, absInfo, bool, error) {
	paths := []string{path}
	if path == "" {
		paths, _ = filepath.Glob("/dev/input/event*")
	}
	for _, name := range paths {
		f, err := os.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
		if err != nil {
			continue
		}
		var properties [8]byte
		const getProperties = 0x80084509
		_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), getProperties, uintptr(unsafe.Pointer(&properties)))
		if errno != 0 || properties[0]&2 == 0 { // INPUT_PROP_DIRECT
			f.Close()
			continue
		}
		x, mx := axis(f.Fd(), absMtX)
		y, my := axis(f.Fd(), absMtY)
		_, slot := axis(f.Fd(), absSlot)
		_, tracking := axis(f.Fd(), absTracking)
		multi := mx && my && x.Max > x.Min && y.Max > y.Min && slot && tracking
		if !multi && path != "" {
			x, mx = axis(f.Fd(), absX)
			y, my = axis(f.Fd(), absY)
		}
		if (multi || path != "") && mx && my && x.Max > x.Min && y.Max > y.Min {
			const grab = 0x40044590
			if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), grab, 1); errno == 0 {
				return f, x, y, multi, nil
			}
		}
		f.Close()
	}
	return nil, absInfo{}, absInfo{}, false, errors.New("сенсор Kindle не найден или уже занят")
}

func taps(ctx context.Context, path string, w, h int) (<-chan Tap, <-chan error, error) {
	f, ax, ay, multi, err := openTouch(path)
	if err != nil {
		return nil, nil, err
	}
	result := make(chan Tap, 1)
	done := make(chan error, 1)
	normalize := func(value int32, a absInfo, maxi int) int {
		return max(0, min(maxi-1, int((int64(value)-int64(a.Min))*int64(maxi-1)/int64(a.Max-a.Min))))
	}
	go func() {
		defer f.Close()
		defer close(result)
		var from image.Point
		point := image.Pt(normalize(ax.Value, ax, w), normalize(ay.Value, ay, h))
		var down, started, released bool
		var slot int32
		header := int(unsafe.Sizeof(syscall.Timeval{}))
		buf := make([]byte, header+8)
		for {
			n, err := syscall.Read(int(f.Fd()), buf)
			if err == syscall.EAGAIN || err == syscall.EINTR {
				select {
				case <-ctx.Done():
					return
				case <-time.After(22 * time.Millisecond):
				}
				continue
			}
			if err != nil || n != len(buf) {
				if err == nil {
					err = io.ErrUnexpectedEOF
				}
				done <- err
				return
			}
			kind := binary.LittleEndian.Uint16(buf[header:])
			code := binary.LittleEndian.Uint16(buf[header+2:])
			value := int32(binary.LittleEndian.Uint32(buf[header+4:]))
			if kind == evAbs && code == absSlot {
				slot = value
			}
			if kind == evAbs && slot == 0 {
				switch {
				case multi && code == absTracking:
					down = value >= 0
					if down {
						started, released = false, false
					} else {
						released = true
					}
				case (multi && code == absMtX) || (!multi && code == absX):
					point.X = normalize(value, ax, w)
				case (multi && code == absMtY) || (!multi && code == absY):
					point.Y = normalize(value, ay, h)
				}
			}
			if !multi && kind == evKey && code == btnTouch {
				down = value > 0
				if down {
					started, released = false, false
				} else {
					released = true
				}
			}
			if kind == evSyn && code == 0 {
				if down && !started {
					from, started = point, true
				}
				if released {
					if started {
						select {
						case result <- Tap{from, point}:
						case <-ctx.Done():
							return
						}
					}
					released, started = false, false
				}
			}
		}
	}()
	return result, done, nil
}
