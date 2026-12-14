package main

import (
	"encoding/base64"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestWeekStartsOnMondayAcrossYears(t *testing.T) {
	sunday, _ := time.Parse(dateFormat, "2027-01-03")
	if got := startOfWeek(sunday).Format(dateFormat); got != "2026-12-28" {
		t.Fatalf("startOfWeek: %s", got)
	}
	week := demoWeek()
	if err := week.validate(); err != nil {
		t.Fatal(err)
	}
	week.Days[4].Date = week.Days[5].Date
	if err := week.validate(); err == nil {
		t.Fatal("accepted duplicate date")
	}
}

func TestReadTokenKeepsOnlyWidgetAccess(t *testing.T) {
	widget := strings.Repeat("x", 32)
	code := func(server string) string {
		return "hhc1." + base64.RawURLEncoding.EncodeToString([]byte(`{"s":"`+server+`","w":"`+widget+`","t":"write-key","k":"private"}`))
	}
	token, err := readToken([]byte(code(origin)))
	if err != nil || token != widget {
		t.Fatal("did not extract widget token")
	}
	if _, err := readToken([]byte(code("https://example.net"))); err == nil {
		t.Fatal("accepted an unrelated origin")
	}
}

func TestBadImportPreservesConnectionAndCache(t *testing.T) {
	state := t.TempDir()
	token := strings.Repeat("x", 32)
	for name, contents := range map[string]string{
		"widget-token": token,
		"week.json":    "saved week",
		"connect.txt":  "bad",
	} {
		if err := os.WriteFile(filepath.Join(state, name), []byte(contents), 0600); err != nil {
			t.Fatal(err)
		}
	}
	got, err := importToken(state, filepath.Join(state, "connect.txt"))
	if err == nil || got != token {
		t.Fatal("bad import must report an error and keep the previous connection")
	}
	cache, err := os.ReadFile(filepath.Join(state, "week.json"))
	if err != nil || string(cache) != "saved week" {
		t.Fatal("bad import changed the previous cache")
	}
}
