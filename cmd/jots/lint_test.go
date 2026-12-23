package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestLintPath(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	if err := os.Mkdir(filepath.Join(home, "nested"), 0755); err != nil {
		t.Fatal(err)
	}
	for name, content := range map[string]string{
		"clean.md":       "---\ntitle: OK\n---",
		"ignored.txt":    "Text",
		"invalid.md":     "---\ntags: a, a\n---",
		"nested/note.md": "# Heading",
		"unclosed.md":    "---\ntitle: Oops",
	} {
		if err := os.WriteFile(filepath.Join(home, name), []byte(content), 0644); err != nil {
			t.Fatal(err)
		}
	}
	var out strings.Builder
	if !cmdLint([]string{home}, &out) {
		t.Fatal("expected lint findings")
	}
	want := "~/invalid.md [line 2: duplicate tag \"a\"]\n~/nested/note.md [no frontmatter]\n~/unclosed.md [unclosed frontmatter]\n"
	if out.String() != want {
		t.Fatalf("directory lint = %q", out.String())
	}
	out.Reset()
	if cmdLint([]string{filepath.Join(home, "clean.md")}, &out) || out.Len() != 0 {
		t.Fatalf("clean note lint = %q", out.String())
	}
	if !cmdLint([]string{filepath.Join(home, "nested/note.md")}, &out) || out.String() != "~/nested/note.md [no frontmatter]\n" {
		t.Fatalf("single note lint = %q", out.String())
	}
	if _, err := os.Stat(filepath.Join(home, jotsDir)); !os.IsNotExist(err) {
		t.Fatal("lint created an index directory")
	}
}

func TestLintProject(t *testing.T) {
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	root := filepath.Join(home, "project")
	if err := exec.Command("git", "init", "-q", root).Run(); err != nil {
		t.Fatal(err)
	}
	cwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := os.Chdir(cwd); err != nil {
			t.Error(err)
		}
	})
	if err := os.Mkdir(filepath.Join(root, "docs"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chdir(filepath.Join(root, "docs")); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"docs/promoted.md", "README.md", "../other.md"} {
		if err := os.WriteFile(filepath.Join(root, name), nil, 0644); err != nil {
			t.Fatal(err)
		}
	}
	saveIndex(home, []indexEntry{
		{Path: filepath.Join(root, "docs/promoted.md"), Root: root},
		{Path: filepath.Join(home, "other.md"), Root: home},
		{Path: filepath.Join(root, "stale.md"), Root: root},
		{Path: filepath.Join(root, "jots/indexed.md"), Root: root},
	})
	var out strings.Builder
	want := "~/project/docs/promoted.md [no frontmatter]\n"
	if !cmdLint(nil, &out) || out.String() != want {
		t.Fatalf("project without jots directory = %q", out.String())
	}

	if err := os.MkdirAll(filepath.Join(root, "jots/nested"), 0755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"indexed.md", "nested/unindexed.md"} {
		if err := os.WriteFile(filepath.Join(root, "jots", name), nil, 0644); err != nil {
			t.Fatal(err)
		}
	}
	out.Reset()
	want += "~/project/jots/indexed.md [no frontmatter]\n~/project/jots/nested/unindexed.md [no frontmatter]\n"
	if !cmdLint(nil, &out) || out.String() != want {
		t.Fatalf("project lint = %q", out.String())
	}
	if len(loadIndex(home)) != 4 {
		t.Fatal("project lint changed the index")
	}
}
