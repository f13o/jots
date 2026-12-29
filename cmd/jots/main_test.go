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

func TestArchive(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	path := filepath.Join(home, "note.md")
	const source = "---\ntags: specs\n---\nBody"
	if err := os.WriteFile(path, []byte(source), 0644); err != nil {
		t.Fatal(err)
	}
	saveIndex(home, []indexEntry{{Path: path}})
	cmdArchive("archive", []string{path})
	cmdArchive("archive", []string{path})
	cmdNew([]string{"--no-editor", "-d", home, "active"})

	check := func(want string, args ...string) {
		t.Helper()
		var out strings.Builder
		cmdLs(args, &out)
		if got := out.String(); got != want {
			t.Errorf("ls %v = %q, want %q", args, got, want)
		}
	}
	check("~/active.md\n")
	check("~/active.md\n", "--lint")
	check("~/note.md\n", "--archived", "-t", "specs", "-p", filepath.Base(home))
	check("~/note.md\n~/active.md\n", "--all")
	check("", "--archived", "-re", "active.md")

	dst := filepath.Join(home, "renamed.md")
	cmdMv([]string{path, dst})
	check("~/renamed.md\n", "--archived", "--lint")
	cmdArchive("unarchive", []string{dst})
	check("", "--archived")
	check("~/renamed.md\n~/active.md\n")
	if data, err := os.ReadFile(dst); err != nil || string(data) != source {
		t.Fatalf("note after archiving = %q, %v", data, err)
	}
}
