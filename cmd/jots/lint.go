package main

import (
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

func lintNote(path string) ([]string, string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, "", err
	}
	source := string(data)
	if !hasFrontmatter(source) {
		return nil, "no frontmatter", nil
	}
	tags, err := parseTags(source)
	if err != nil {
		return nil, err.Error(), nil
	}
	return tags, "", nil
}

func lintSuffix(issue string, out io.Writer) string {
	if issue == "" {
		return ""
	}
	label := "[" + issue + "]"
	if file, ok := out.(*os.File); ok {
		if info, err := file.Stat(); err == nil && info.Mode()&os.ModeCharDevice != 0 {
			label = "\x1b[33m" + label + "\x1b[39m"
		}
	}
	return " " + label
}

func cmdLint(args []string, out io.Writer) bool {
	if len(args) > 1 {
		fatal("usage: jots lint [path]")
	}
	home, _ := os.UserHomeDir()
	found := false
	check := func(path string) error {
		_, issue, err := lintNote(path)
		if err != nil {
			return err
		}
		if issue != "" {
			fmt.Fprintln(out, displayPath(path, home)+lintSuffix(issue, out))
			found = true
		}
		return nil
	}

	var target string
	indexed := make(map[string]bool)
	if len(args) == 0 {
		cwd, err := os.Getwd()
		if err != nil {
			fatal("cannot determine current directory: %v", err)
		}
		root := projectRoot(cwd)
		target = filepath.Join(root, "jots")
		for _, entry := range loadIndex(home) {
			if entry.Root == "" {
				entry.Root = projectRoot(entry.Path)
			}
			if entry.Root != root || indexed[entry.Path] {
				continue
			}
			indexed[entry.Path] = true
			if err := check(entry.Path); err != nil && !os.IsNotExist(err) {
				fatal("%v", err)
			}
		}
	} else {
		target = args[0]
	}

	err := filepath.WalkDir(target, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			if len(args) == 0 && path == target && os.IsNotExist(err) {
				return nil
			}
			return err
		}
		if entry.IsDir() || indexed[path] {
			return nil
		}
		if path == target || (entry.Type().IsRegular() && strings.EqualFold(filepath.Ext(path), ".md")) {
			return check(path)
		}
		return nil
	})
	if err != nil {
		fatal("%v", err)
	}
	return found
}
