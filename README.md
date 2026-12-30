# jots

Plural for *jot*.

Jot fast, tidy up later.

## Install

```text
go install github.com/f13o/jots/cmd/jots@latest
```

## Take notes

```text
jots new [flags] title 
```

- `title` -- becomes the filename and `{{title}}` in the template (default: template
  name)
- `-d path` -- where to write the file (default: `./jots/`)
- `-t name` -- template to use (default: `default`)
- `--no-editor` -- create and index the note, then print its path without opening an
  editor

### Examples

```text
jots new                            # ./jots/default.md
jots new meeting                    # ./jots/meeting.md
jots new file with long title       # ./jots/file-with-long-title.md
jots new -d ~/notes meeting         # ~/notes/meeting.md
jots new -t standup retro           # ./jots/retro.md using standup template
```

If the file already exists, a counter is appended: `meeting-2.md`, `meeting-3.md`.
The output directory is created if it does not exist. Run `jots new` from the project
root to keep its notes together; the command does not search for a project root.

### Jot faster with an alias

```text
alias jot="jots new"
```

## Tidy up: Jots Index

Every document you crate with jot is mapped into the Jot Index (`~/.jots/index.json`) so
you can find later and tidy up as you need:

```text
jots ls             # list active notes

jots add            # index an existing note
jots mv             # move/rename a note
jots prune          # remove stale entries from the index
```

Filter indexed notes by project root or frontmatter tags:

```text
jots ls -p .                         # current Git project
jots ls -p afp,iam                   # either project
jots ls -t learning,specs           # either tag
jots ls -p afp,iam -t learning,specs # either project and either tag
```

Without a filter, `jots ls` includes every active note. Outside a Git repository,
the note's parent directory is its project root. Tags use a comma-separated
frontmatter value, such as `tags: learning, specs`. Each tag must contain letters,
numbers, spaces, `_`, or `-`; empty and duplicate tags are invalid. Spaces are
accepted, but `jots` suggests replacing them with `_`. Searches refresh changed
frontmatter in the index automatically, so no sync command is needed after editing
an indexed note.

Use `jots mv <src> <dst>` as normal `mv` UNIX command to keep the index aware.

To promote a note into a project document, move it out of `jots/` with `jots mv`,
for example `jots mv jots/meeting.md docs/meeting.md`. The destination directory
must already exist. The index follows the moved file, and the file can then be
tracked by Git according to the project's ignore rules. Choose a destination
filename that does not already exist; `jots mv` can replace an existing file.

After moving a file or directory outside Jots, give the old and new paths
explicitly. Preview the changes first with `-dry`.

```text
jots reindex -dry ~/ws/a ~/ws/w/a
jots reindex ~/ws/a ~/ws/w/a
```

This updates only indexed paths, project locations and roots. It keeps tags,
titles, timestamps and archive status. It leaves the index untouched if an
old note still exists or a destination is missing or already indexed.

### Archive notes

Archiving is personal. It sets a flag in `~/.jots/index.json` and leaves the
Markdown file and its links untouched.

```text
jots archive jots/meeting.md
jots ls --archived          # archived notes only
jots ls --all               # active and archived notes
jots unarchive jots/meeting.md
```

Both listing options work with project, tag, regex and lint filters.
`jots mv` preserves archive status. If you remove the index entry and add the
file again, it starts as active.

## Lint notes

```text
jots lint                  # check the current project
jots lint jots/meeting.md  # check one file
jots lint jots/            # check all .md files recursively, including unindexed notes
jots ls --lint -p .        # list project notes and annotate any issues
```

With no path, `jots lint` checks all existing notes indexed for the current
project, including notes moved into `docs/`. It also checks unindexed Markdown
files under the project's `jots/` directory recursively. Each file is checked
once. The project root is the Git root or the current directory outside Git.

`jots lint` prints only findings and exits with status 1 if it finds any.
It reports missing or unclosed frontmatter and invalid tags. Tags are optional.
Linting a path leaves the notes and index unchanged.

`jots ls` prints plain paths by default. Add `--lint` to append findings such as
`[no frontmatter]` to matching paths. The listing still includes clean notes
and exits successfully when there are findings.

## Templates

Templates live in `~/.jots/templates/`. A default template is created automatically on
first run.

Every new jot can leverage on the basic templating that runs at jot creation.

A template that defines the following variables will have them auto-filled wherever they
appear in the document, both frontmatter and body:

| Variable       | Example                        |
| -------------- | ------------------------------ |
| `{{date}}`     | `2026-03-14`                   |
| `{{datetime}}` | `2026-03-14 10:23:45`          |
| `{{project}}`  | `ws/p/jot` (cwd relative to ~) |
| `{{title}}`    | `meeting`                      |

## Editor

Uses `$EDITOR`, falls back to `$VISUAL`.

## Tooling

With [mise](https://mise.jdx.dev/) installed, run `mise install` to install the Go
version declared in `go.mod`, then use:

```text
mise go:build
mise go:install
mise go:test
mise swift:build
mise swift:run
```

`mise go:build` writes the CLI to `.build/jots`.
`mise go:install` builds it and copies it to `~/go/bin/jots`.

The viewer tasks require macOS and full Xcode. They use `/Applications/Xcode.app`
by default; set `DEVELOPER_DIR` if Xcode is installed elsewhere.

## macOS viewer

Run the SwiftUI viewer with `cd viewer && swift run JotsViewer` (macOS 14 or
newer). The viewer follows your macOS language preferences and supports English
and Spanish, with English as the fallback.

The viewer groups notes by project. Switch between **Active** and **Archived**
in the sidebar. Right-click a note to **Archive** or **Unarchive** it. Links to
archived notes still open in the preview.

Select one or more **Tags** in the sidebar to show a
group for each selected tag. Notes appear in every matching group. Use **Clear
Filter** to return to projects and **Reload** to pick up changes to the index.
Right-click a note in the sidebar and choose **Copy File Path** to copy its
absolute path.

In a note or Markdown preview, click a task checkbox to update the file
immediately. The viewer recognizes `- [ ]`, `- [x]` and `- [X]` and changes
only the character between the brackets.

The viewer renders GitHub alerts in notes and Markdown previews. Start a quote
with `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, or `> [!CAUTION]`.
Put the body on the next quoted line. Text after the marker on the same line
replaces the default heading.

Link icons show where a click will open the destination. **◫** opens Markdown
beside the current note, **▤** previews other local files with macOS Quick Look,
and **↗** opens web links in your default browser. A gray **⊘** marks a disabled
link to a missing or unreadable local file.

Local file links in either Markdown pane replace the preview. Drag the divider
to resize the panes or use **Close Preview** to return to the main note.

Link to a line with `[detail](note.md#L12)`, a range with `note.md#L12-L16`,
or several passages with `note.md#L12-L16,L24,L30-L32`. Count from line 1
of the file, including frontmatter and blank lines. The preview scrolls to
the first match and highlights all matches for three seconds.

Right-click a local link to open the file, copy its path, or reveal it in
Finder. Disabled links still offer **Copy File Path**. Right-click a web
link to open it in your browser or copy its URL.
