package main

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestReindex(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	old := filepath.Join(home, "a")
	dst := filepath.Join(home, "w/a")
	if err := os.MkdirAll(dst, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dst, "note.md"), []byte("body"), 0644); err != nil {
		t.Fatal(err)
	}
	note := indexEntry{
		Path: filepath.Join(old, "note.md"), Root: old, Project: "a",
		Archived: true, Tags: []string{"learning"}, Title: "Title",
		Created: "2026-12-30", Modified: 42, Size: 4,
	}
	other := indexEntry{Path: filepath.Join(home, "another/note.md")}
	before := []indexEntry{note, other}
	saveIndex(home, before)
	if err := cmdReindex([]string{"-dry", old, dst}); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(loadIndex(home), before) {
		t.Fatal("preview changed index")
	}
	moved := note
	moved.Path, moved.Root, moved.Project = filepath.Join(dst, "note.md"), dst, "w/a"
	for _, extra := range []indexEntry{moved, {Path: filepath.Join(old, "missing.md")}} {
		index := []indexEntry{note, extra}
		saveIndex(home, index)
		if err := cmdReindex([]string{old, dst}); err == nil || !reflect.DeepEqual(loadIndex(home), index) {
			t.Fatal("expected move to fail without saving changes")
		}
	}
	saveIndex(home, before)
	for range 2 {
		if err := cmdReindex([]string{old, dst}); err != nil {
			t.Fatal(err)
		}
		if got := loadIndex(home); !reflect.DeepEqual(got, []indexEntry{moved, other}) {
			t.Fatalf("unexpected index: %v", got)
		}
	}
}
