package main

import (
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"strings"
	"time"

	"golang.org/x/image/font"
	"golang.org/x/image/font/gofont/gobold"
	"golang.org/x/image/font/gofont/goregular"
	"golang.org/x/image/font/opentype"
	"golang.org/x/image/math/fixed"
)

var (
	ink         = color.Gray{Y: 0}
	paper       = color.Gray{Y: 255}
	ruleInk     = color.Gray{Y: 130}
	selectedInk = color.Gray{Y: 232}
	shortDays   = [...]string{"ВС", "ПН", "ВТ", "СР", "ЧТ", "ПТ", "СБ"}
	weekdays    = [...]string{"Воскресенье", "Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота"}
	months      = [...]string{"января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"}
)

type Hit struct {
	image.Rectangle
	Action string
}

type Screen struct {
	wide   bool
	today  time.Time
	date   time.Time
	week   Week
	page   int
	status string
}

type Renderer struct {
	title, header, normal, small font.Face
}

func makeRenderer(scale float64) (Renderer, error) {
	regular, err := opentype.Parse(goregular.TTF)
	if err != nil {
		return Renderer{}, err
	}
	bold, err := opentype.Parse(gobold.TTF)
	if err != nil {
		return Renderer{}, err
	}
	face := func(f *opentype.Font, n float64) (font.Face, error) {
		return opentype.NewFace(f, &opentype.FaceOptions{Size: n * scale, DPI: 72, Hinting: font.HintingFull})
	}
	var r Renderer
	for _, p := range []struct {
		target *font.Face
		font   *opentype.Font
		size   float64
	}{
		{&r.title, bold, 52}, {&r.header, bold, 40}, {&r.normal, regular, 33}, {&r.small, regular, 27},
	} {
		*p.target, err = face(p.font, p.size)
		if err != nil {
			return Renderer{}, err
		}
	}
	return r, nil
}

func box(img *image.Gray, rect image.Rectangle, tint color.Gray) {
	draw.Draw(img, rect, image.NewUniform(tint), image.Point{}, draw.Src)
}

func textWidth(f font.Face, s string) int { return font.MeasureString(f, s).Ceil() }

func line(img *image.Gray, f font.Face, s string, x, y, width int) {
	if width <= 0 {
		return
	}
	if textWidth(f, s) > width {
		runes := []rune(s)
		lo, hi := 0, len(runes)
		for lo < hi {
			mid := lo + (hi-lo+1)/2
			if textWidth(f, string(runes[:mid])+"…") <= width {
				lo = mid
			} else {
				hi = mid - 1
			}
		}
		s = string(runes[:lo]) + "…"
	}
	d := font.Drawer{Dst: img, Src: image.NewUniform(ink), Face: f, Dot: fixed.P(x, y)}
	d.DrawString(s)
}

func wrap(f font.Face, s string, width int) []string {
	var rows []string
	var row string
	for _, word := range strings.Fields(s) {
		candidate := word
		if row != "" {
			candidate = row + " " + word
		}
		if row != "" && textWidth(f, candidate) > width {
			rows = append(rows, row)
			row = word
		} else {
			row = candidate
		}
	}
	if row != "" {
		rows = append(rows, row)
	}
	return rows
}

func rotateForPanel(src *image.Gray) *image.Gray {
	w, h := src.Bounds().Dx(), src.Bounds().Dy()
	dst := image.NewGray(image.Rect(0, 0, h, w))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			dst.SetGray(y, w-1-x, src.GrayAt(x, y))
		}
	}
	return dst
}

func (r Renderer) render(s Screen, w, h int) (*image.Gray, []Hit, int) {
	if s.wide {
		w, h = h, w
	}
	img := image.NewGray(image.Rect(0, 0, w, h))
	box(img, img.Bounds(), paper)
	unit := func(n int) int { return n * min(w, h) / 1072 }
	margin := unit(22)
	footerH := unit(76)
	footerY := h - margin - footerH
	agendaX := margin
	yp := margin + unit(60)
	var hits []Hit

	if s.wide {
		start := startOfWeek(s.date)
		end := start.AddDate(0, 0, 6)
		heading := fmt.Sprintf("%d–%d %s", start.Day(), end.Day(), months[end.Month()-1])
		if start.Month() != end.Month() {
			heading = fmt.Sprintf("%d %s – %d %s", start.Day(), months[start.Month()-1], end.Day(), months[end.Month()-1])
		}
		line(img, r.title, heading, margin, yp, w-2*margin)
		yp += unit(22)
		box(img, image.Rect(margin, yp, w-margin, yp+2), ink)
		columnW := unit(192)
		rowH := (footerY - yp) / 7
		for i := 0; i < 7; i++ {
			day := start.AddDate(0, 0, i)
			y0 := yp + i*rowH
			rect := image.Rect(margin, y0, margin+columnW, y0+rowH)
			if day.Format(dateFormat) == s.date.Format(dateFormat) {
				box(img, rect, ink)
				box(img, rect.Inset(3), selectedInk)
			} else {
				box(img, image.Rect(rect.Min.X, y0+rowH-1, rect.Max.X, y0+rowH), ruleInk)
			}
			label := fmt.Sprintf("%s %02d", shortDays[day.Weekday()], day.Day())
			line(img, r.normal, label, margin+(columnW-textWidth(r.normal, label))/2, y0+rowH/2+unit(12), columnW-4)
			hits = append(hits, Hit{rect, "day:" + day.Format(dateFormat)})
		}
		x := margin + columnW + unit(12)
		box(img, image.Rect(x, yp, x+1, footerY), ruleInk)
		agendaX = x + unit(17)
		yp += unit(55)
	}
	title := fmt.Sprintf("%s, %d %s", weekdays[s.date.Weekday()], s.date.Day(), months[s.date.Month()-1])
	line(img, r.header, title, agendaX, yp, w-margin-agendaX)
	yp += unit(36)
	if s.status != "" {
		line(img, r.small, s.status, agendaX, yp, w-margin-agendaX)
	} else if !s.week.Generated.IsZero() {
		line(img, r.small, "Сводка от "+s.week.Generated.Format("02.01 в 15:04"), agendaX, yp, w-margin-agendaX)
	}
	yp += unit(18)
	box(img, image.Rect(agendaX, yp, w-margin, yp+1), ruleInk)
	yp += unit(47)
	events, known := s.week.events(s.date)
	if !known {
		line(img, r.normal, "Выбери «Обновить», чтобы загрузить неделю.", agendaX, yp, w-margin-agendaX)
	}
	if known && len(events) == 0 {
		line(img, r.normal, "На этот день событий нет.", agendaX, yp, w-margin-agendaX)
	}

	maxRows := 0
	eventCount := 0
	clockW := unit(198)
	for i := s.page; i < len(events); i++ {
		ev := events[i]
		eventX := agendaX + clockW
		eventW := w - margin - eventX
		titles := wrap(r.normal, ev.Title, eventW)
		details := wrap(r.small, strings.Join(nonEmpty(ev.Who, ev.Location, ev.Note), " · "), eventW)
		rowHeight := unit(42)*max(1, len(titles)) + unit(34)*len(details) + unit(32)
		if yp+rowHeight > footerY && eventCount > 0 {
			maxRows = i
			break
		}
		line(img, r.small, ev.Time, agendaX, yp, clockW-unit(12))
		for _, t := range titles {
			if yp >= footerY {
				break
			}
			line(img, r.normal, t, eventX, yp, eventW)
			yp += unit(42)
		}
		for _, d := range details {
			if yp >= footerY {
				break
			}
			line(img, r.small, d, eventX, yp, eventW)
			yp += unit(34)
		}
		if yp+unit(16) < footerY {
			box(img, image.Rect(agendaX, yp-unit(8), w-margin, yp-unit(8)+1), ruleInk)
		}
		yp += unit(32)
		eventCount++
	}

	box(img, image.Rect(margin, footerY, w-margin, footerY+2), ink)
	buttons := []struct{ key, label string }{{"previous", "‹"}, {"today", "Сегодня"}, {"refresh", "Обновить"}, {"rotate", "Повернуть"}, {"exit", "Выход"}, {"next", "›"}}
	for i, b := range buttons {
		left := margin + i*(w-2*margin)/len(buttons)
		right := margin + (i+1)*(w-2*margin)/len(buttons)
		if i > 0 {
			box(img, image.Rect(left, footerY+unit(10), left+1, h-margin), ruleInk)
		}
		line(img, r.small, b.label, left+(right-left-textWidth(r.small, b.label))/2, footerY+unit(48), right-left-4)
		hits = append(hits, Hit{image.Rect(left, footerY, right, h), "button:" + b.key})
	}
	return img, hits, maxRows
}

func nonEmpty(values ...string) []string {
	var result []string
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			result = append(result, value)
		}
	}
	return result
}
