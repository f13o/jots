package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
)

func cmdReindex(args []string) error {
	fs := flag.NewFlagSet("reindex", flag.ExitOnError)
	dry := fs.Bool("dry", false, "preview path changes")
	fs.Parse(args)
	if fs.NArg() != 2 {
		return fmt.Errorf("usage: jots reindex [-dry] <old> <new>")
	}
	src, err := filepath.Abs(fs.Arg(0))
	if err != nil {
		return err
	}
	dst, err := filepath.Abs(fs.Arg(1))
	if err != nil {
		return err
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	index := loadIndex(home)
	changed, err := relocate(index, home, src, dst)
	if err != nil {
		return err
	}
	if changed && !*dry {
		saveIndex(home, index)
	}
	return nil
}

func relocate(index []indexEntry, home, src, dst string) (bool, error) {
	move := func(path string) (string, bool) {
		rel, err := filepath.Rel(src, path)
		if err != nil || !filepath.IsLocal(rel) {
			return path, false
		}
		return filepath.Join(dst, rel), true
	}
	paths := make(map[string]bool)
	for _, e := range index {
		paths[e.Path] = true
	}
	changed := false
	for i, e := range index {
		path, matched := move(e.Path)
		if !matched {
			continue
		}
		if _, err := os.Lstat(e.Path); err == nil {
			return false, fmt.Errorf("source still exists: %s", e.Path)
		} else if !os.IsNotExist(err) {
			return false, err
		}
		if paths[path] {
			return false, fmt.Errorf("already indexed: %s", path)
		}
		info, err := os.Stat(path)
		if err != nil {
			return false, err
		}
		if !info.Mode().IsRegular() {
			return false, fmt.Errorf("not a regular file: %s", path)
		}
		paths[path] = true
		index[i].Path = path
		if root, ok := move(e.Root); ok {
			index[i].Root = root
		} else {
			index[i].Root = projectRoot(path)
		}
		project := e.Project
		if !filepath.IsAbs(project) {
			project = filepath.Join(home, project)
		}
		if dir, ok := move(project); ok {
			index[i].Project = projectFromDir(dir, home)
		} else {
			index[i].Project = projectFromDir(filepath.Dir(path), home)
		}
		fmt.Printf("%s -> %s\n", e.Path, path)
		changed = true
	}
	return changed, nil
}
