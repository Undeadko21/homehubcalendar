//go:build !linux

package main

import (
	"context"
	"errors"
	"image"
)

type Tap struct{ From, To image.Point }

func taps(context.Context, string, int, int) (<-chan Tap, <-chan error, error) {
	return nil, nil, errors.New("сенсор доступен только на Kindle")
}
