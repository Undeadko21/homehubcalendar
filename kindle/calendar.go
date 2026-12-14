package main

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const origin = "https://homehubcalendar.ru"
const dateFormat = "2006-01-02"

var tokenFormat = regexp.MustCompile(`^[A-Za-z0-9_-]{32}$`)

type Event struct {
	Title    string `json:"title"`
	Time     string `json:"time"`
	Who      string `json:"who"`
	Location string `json:"location"`
	Note     string `json:"note"`
}

type Day struct {
	Date   string  `json:"date"`
	Events []Event `json:"events"`
}

type Week struct {
	Generated time.Time `json:"generated"`
	Days      []Day     `json:"days"`
}

func startOfWeek(date time.Time) time.Time {
	return date.AddDate(0, 0, -(int(date.Weekday())+6)%7)
}

func (w Week) validate() error {
	if w.Generated.IsZero() || len(w.Days) != 7 {
		return errors.New("неполная неделя")
	}
	first, err := time.Parse(dateFormat, w.Days[0].Date)
	if err != nil || first.Weekday() != time.Monday {
		return errors.New("неделя начинается не с понедельника")
	}
	for i, day := range w.Days {
		if day.Date != first.AddDate(0, 0, i).Format(dateFormat) {
			return errors.New("нарушен порядок дат")
		}
	}
	return nil
}

func (w Week) events(date time.Time) ([]Event, bool) {
	for _, day := range w.Days {
		if day.Date == date.Format(dateFormat) {
			return day.Events, true
		}
	}
	return nil, false
}

func readToken(data []byte) (string, error) {
	input := strings.TrimSpace(string(data))
	if encoded, ok := strings.CutPrefix(input, "hhc1."); ok {
		raw, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(encoded, "="))
		var code struct {
			Server string `json:"s"`
			Widget string `json:"w"`
		}
		if err != nil || json.Unmarshal(raw, &code) != nil || strings.TrimSuffix(code.Server, "/") != origin {
			return "", errors.New("нужен код подключения HomeHubCalendar")
		}
		input = code.Widget
	}
	if !tokenFormat.MatchString(input) {
		return "", errors.New("нужен токен виджета")
	}
	return input, nil
}

func stateWrite(path string, content []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".pending-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(content); err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}

func importToken(state, path string) (string, error) {
	keyPath := filepath.Join(state, "widget-token")
	previous, previousErr := os.ReadFile(keyPath)
	saved, savedErr := readToken(previous)
	if errors.Is(previousErr, os.ErrNotExist) {
		savedErr = nil
	} else if previousErr != nil {
		savedErr = previousErr
	}
	if path == "" {
		return saved, savedErr
	}
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return saved, savedErr
	}
	if err != nil {
		return saved, err
	}
	data, readErr := io.ReadAll(io.LimitReader(f, 8193))
	f.Close()
	if readErr != nil || len(data) > 8192 {
		return saved, errors.New("не удалось прочитать код подключения")
	}
	token, err := readToken(data)
	if err != nil {
		return saved, err
	}
	if token != saved {
		if err = os.Remove(filepath.Join(state, "week.json")); err != nil && !errors.Is(err, os.ErrNotExist) {
			return saved, err
		}
		if err = stateWrite(keyPath, []byte(token)); err != nil {
			return saved, err
		}
	}
	if err = os.Remove(path); err != nil {
		return token, errors.New("удалите connect.txt с читалки")
	}
	return token, nil
}

func fetchWeek(token string, start time.Time) (Week, error) {
	var week Week
	query := url.Values{"days": {"7"}, "week": {"true"}}
	if !start.IsZero() {
		query.Set("date_from", startOfWeek(start).Format(dateFormat))
	}
	req, _ := http.NewRequest(http.MethodGet, origin+"/api/widget?"+query.Encode(), nil)
	req.Header.Set("X-Widget-Token", token)
	client := http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	res, err := client.Do(req)
	if err != nil {
		return week, errors.New("нет связи с календарём")
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case http.StatusUnauthorized, http.StatusForbidden:
		return week, errors.New("сервер не принял код подключения")
	case http.StatusOK:
	default:
		return week, fmt.Errorf("календарь недоступен (%d)", res.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, 512*1024+1))
	if err != nil || len(body) > 512*1024 || json.Unmarshal(body, &week) != nil {
		return Week{}, errors.New("не удалось прочитать расписание")
	}
	if err = week.validate(); err != nil {
		return Week{}, err
	}
	if !start.IsZero() && week.Days[0].Date != startOfWeek(start).Format(dateFormat) {
		return Week{}, errors.New("сервер вернул другую неделю")
	}
	return week, nil
}

func demoWeek() Week {
	date := time.Date(2026, 12, 14, 14, 0, 0, 0, time.FixedZone("Екатеринбург", 5*3600))
	week := Week{Generated: date}
	for i := 0; i < 7; i++ {
		week.Days = append(week.Days, Day{Date: date.AddDate(0, 0, i).Format(dateFormat)})
	}
	week.Days[0].Events = []Event{
		{Title: "Отвезти в школу", Time: "08:30–09:00", Who: "Миша", Note: "Везёт Саша"},
		{Title: "Музыкальная школа", Time: "17:30–18:15", Who: "Миша", Location: "Большой зал"},
		{Title: "Семейный ужин", Time: "19:30", Location: "Дома"},
	}
	week.Days[2].Events = []Event{{Title: "Бассейн", Time: "18:00–19:00", Who: "Лена"}}
	return week
}
