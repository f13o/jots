package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNewWithoutEditor(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("EDITOR", "")
	t.Setenv("VISUAL", "")
	dir := filepath.Join(home, "jots")

	cmdNew([]string{"--no-editor", "-d", dir, "Meeting notes"})

	path := filepath.Join(dir, "meeting-notes.md")
	note, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(note), "title: Meeting notes") {
		t.Fatalf("missing template title in %q", note)
	}
	index := loadIndex(home)
	if len(index) != 1 || index[0].Path != path {
		t.Fatalf("index = %v", index)
	}
}
