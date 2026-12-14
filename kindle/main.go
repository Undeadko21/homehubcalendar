package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"image"
	"image/png"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

func writeImage(path string, img image.Image) error {
	file, err := os.Create(path)
	if err != nil {
		return err
	}
	writeErr := png.Encode(file, img)
	closeErr := file.Close()
	if writeErr != nil {
		return writeErr
	}
	return closeErr
}

func run() error {
	preview := flag.String("preview", "", "отрисовать PNG с демо-данными и завершить работу")
	portrait := flag.Bool("portrait", false, "открыть вертикальный день")
	state := flag.String("state", "/var/local/homehubcalendar", "каталог токена и офлайн-кэша")
	connection := flag.String("connect", "", "файл для однократного импорта кода подключения")
	touch := flag.String("touch", "", "устройство сенсора Linux (определяется автоматически)")
	width := flag.Int("width", 1072, "ширина панели в вертикальной ориентации")
	height := flag.Int("height", 1448, "высота панели в вертикальной ориентации")
	flag.Parse()
	if *width < 400 || *height < 500 || *width >= *height || *height > 2400 {
		return errors.New("неподдерживаемый размер экрана")
	}
	renderer, err := makeRenderer(float64(*width) / 1072)
	if err != nil {
		return err
	}
	s := Screen{wide: !*portrait}
	if *preview != "" {
		s.week = demoWeek()
		s.today = s.week.Generated
		s.date = s.today
		img, _, _ := renderer.render(s, *width, *height)
		return writeImage(*preview, img)
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if err = os.MkdirAll(*state, 0700); err != nil {
		return err
	}
	token, tokenErr := importToken(*state, *connection)
	cachePath := filepath.Join(*state, "week.json")
	if data, err := os.ReadFile(cachePath); err == nil && token != "" {
		var week Week
		if json.Unmarshal(data, &week) == nil && week.validate() == nil {
			s.week = week
		}
	}
	now := func() time.Time {
		zone := time.FixedZone("Екатеринбург", 5*3600)
		if !s.week.Generated.IsZero() {
			zone = s.week.Generated.Location()
		}
		return time.Now().In(zone)
	}
	s.today = now()
	s.date = s.today
	if tokenErr != nil {
		s.status = tokenErr.Error()
	} else if token == "" {
		s.status = "Скопируй код подключения в connect.txt."
	}

	target, err := exec.LookPath("eips")
	if err != nil {
		return errors.New("штатная команда eips недоступна на Kindle")
	}
	f, err := os.CreateTemp("/tmp", "homehub-*.png")
	if err != nil {
		return err
	}
	f.Close()
	defer os.Remove(f.Name())
	var hits []Hit
	more := 0
	drawScreen := func() error {
		var img *image.Gray
		img, hits, more = renderer.render(s, *width, *height)
		if s.wide {
			img = rotateForPanel(img)
		}
		if err := writeImage(f.Name(), img); err != nil {
			return err
		}
		return exec.CommandContext(ctx, target, "-g", f.Name()).Run()
	}

	input, failed, err := taps(ctx, *touch, *width, *height)
	if err != nil {
		return err
	}
	if err = drawScreen(); err != nil {
		return err
	}
	refresh := func(start time.Time) error {
		if token == "" {
			if tokenErr != nil {
				s.status = tokenErr.Error()
			} else {
				s.status = "Скопируй код подключения в connect.txt."
			}
			return nil
		}
		s.status = "Загружаю расписание…"
		if err := drawScreen(); err != nil {
			return err
		}
		week, err := fetchWeek(token, start)
		if err != nil {
			s.status = err.Error()
			return nil
		}
		s.week = week
		s.today = now()
		if start.IsZero() {
			s.date = s.today
		}
		s.page, s.status = 0, ""
		data, err := json.Marshal(week)
		if err == nil {
			err = stateWrite(cachePath, data)
		}
		if err != nil {
			s.status = "Не удалось сохранить неделю для просмотра без Wi-Fi."
		}
		return nil
	}
	if _, known := s.week.events(s.date); token != "" && !known && tokenErr == nil {
		if err = refresh(time.Time{}); err != nil {
			return err
		}
	}
	if _, known := s.week.events(s.date); !known && len(s.week.Days) > 0 {
		date, err := time.ParseInLocation(dateFormat, s.week.Days[0].Date, s.today.Location())
		if err == nil {
			s.date = date
			if s.status != "" {
				s.status = strings.TrimRight(s.status, ".") + ". "
			}
			s.status += "Показана сохранённая неделя."
		}
	}
	if err = drawScreen(); err != nil {
		return err
	}

	logical := func(p image.Point) image.Point {
		if s.wide {
			return image.Pt(*height-1-p.Y, p.X)
		}
		return p
	}
	move := func(step int) error {
		if s.wide {
			step *= 7
		}
		s.date = s.date.AddDate(0, 0, step)
		s.page, s.status = 0, ""
		if _, known := s.week.events(s.date); !known {
			return refresh(s.date)
		}
		return nil
	}
	const idleTimeout = 5 * time.Minute
	idle := time.NewTimer(idleTimeout)
	defer idle.Stop()
	var previousPages []int
	for {
		select {
		case <-idle.C:
			return nil
		case <-ctx.Done():
			return nil
		case err := <-failed:
			return err
		case tap, ok := <-input:
			if !ok {
				select {
				case err := <-failed:
					return err
				default:
					return nil
				}
			}
			idle.Reset(idleTimeout)
			previousDate, previousOrientation := s.date, s.wide
			from, to := logical(tap.From), logical(tap.To)
			delta := to.Sub(from)
			threshold := *width / 14
			if abs(delta.X) > threshold && abs(delta.X) > abs(delta.Y) {
				step := 1
				if delta.X > 0 {
					step = -1
				}
				if err = move(step); err != nil {
					return err
				}
			} else if abs(delta.Y) > threshold {
				if delta.Y < 0 && more > 0 {
					previousPages = append(previousPages, s.page)
					s.page = more
				}
				if delta.Y > 0 && len(previousPages) > 0 {
					last := len(previousPages) - 1
					s.page = previousPages[last]
					previousPages = previousPages[:last]
				}
			} else if delta.X*delta.X+delta.Y*delta.Y < threshold*threshold {
				for _, hit := range hits {
					if !to.In(hit.Rectangle) {
						continue
					}
					key, value, _ := strings.Cut(hit.Action, ":")
					if key == "day" {
						if date, err := time.ParseInLocation(dateFormat, value, s.date.Location()); err == nil {
							s.date = date
							s.page = 0
						}
					} else {
						switch value {
						case "previous":
							if err = move(-1); err != nil {
								return err
							}
						case "next":
							if err = move(1); err != nil {
								return err
							}
						case "today":
							s.date, s.page = now(), 0
							if _, known := s.week.events(s.date); !known {
								if err = refresh(time.Time{}); err != nil {
									return err
								}
							}
						case "refresh":
							if err = refresh(s.date); err != nil {
								return err
							}
						case "rotate":
							s.wide = !s.wide
							s.page = 0
						case "exit":
							return nil
						default:
							return fmt.Errorf("неизвестное действие %q", strconv.Quote(value))
						}
					}
					break
				}
			}
			if !s.date.Equal(previousDate) || s.wide != previousOrientation || s.page == 0 {
				previousPages = previousPages[:0]
			}
			if err = drawScreen(); err != nil {
				return err
			}
		}
	}
}

func abs(n int) int { return max(n, -n) }

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
