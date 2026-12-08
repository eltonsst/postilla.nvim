# Changelog

## Unreleased

### Added

- `:PostillaCommentFile` to comment on a whole file, exported as a revdiff
  `(file-level)` record.
- Line-range comments from Visual mode and Ex command ranges.
- Range highlighting while writing and range locations in the comment editor.
- Extmark anchors that follow edited buffers and relocate restored comments.
- Stale comment detection with warning markers and safe export blocking.
- Next and previous comment navigation.
- Review preview with source jumps and non-destructive export.
- Virtual-line markers and clearer comment-editor controls.
- Diff review with `:PostillaDiff [revision]`: a files panel, the old version,
  and the working file side by side in a separate tab.
- Branch reviews compare against the commit where the branch forked, as a
  pull request does.
- Comments on deleted lines, exported as `(-)` records with old line numbers.
  Comments on added or changed lines are exported as `(+)` records.
- Reviewed marks per file that clear when the file changes again.
- `:PostillaNextFile`, `:PostillaPrevFile`, `:PostillaReviewed`, and
  `:PostillaDiffClose`.
- `:PostillaPanel` to hide the files panel and give its space to the diff.
- File groups in the panel (Implementation, Tests, Documentation,
  Generated) that can be folded, set by path, generated-code headers, or
  `.gitattributes`. `diff.group_files = false` keeps a flat list.
- An `icons` option that replaces single symbols.
- A `g?` help window in the files panel.
- Double-click in the files panel opens a file or folds a group.
- A unified diff layout next to the split one. `:PostillaLayout` switches
  between them, and `diff.layout` sets the default.
- Removed lines are coloured as removed and added lines as added in both
  layouts, using the colorscheme's diff colours.
- Saved comments show in a box below the lines they are about, with the
  line numbers in its top border and how to edit it in the bottom one.
  `marker.max_lines` (5 by default) sets how many lines of text a box shows.
- A bar in the sign column marks every line of a commented range.
- Winbars in the diff review show the revision it compares against, the
  change the cursor is in ("change 2/5"), and the file's comments. The files
  panel's winbar shows the review's progress.
- A highlight group for every colour Postilla draws, listed in
  `:help postilla-highlights`. Colours are mixed from the colorscheme and
  follow it when it changes.

### Changed

- The comment window uses its own `postilla-comment` filetype instead of
  `markdown`, so Markdown plugins no longer render a comment while it is
  written.
- The comment window at the bottom no longer shows the cursor line highlight
  of the window it was opened from.
- Files panel lines show the file name first, with a file-type icon when
  mini.icons or nvim-web-devicons is installed, then the directory dimmed and
  shortened from the left, and the comment and line counts aligned on the
  right.
- The files panel title is shorter, so it fits the default width.
- The unified layout looks closer to a pull-request page: changed words are
  highlighted, whitespace markers are hidden, and folds show how many
  unchanged lines they hide.
- In the unified layout, `K` shows documentation from the working file's
  language server, `gf` opens the working file at the same line to edit it,
  and `]c` / `[c` jump between changes. `:PostillaDiff` from that file goes
  back to the review at the same line.
- Line numbers of changed lines in the unified layout use the normal text
  colour, so they stay readable on the diff tint, and the cursor's line number
  is highlighted like in a normal buffer.
- `diff.panel_width` also accepts a share of the editor width, such as `0.25`.
- `diff.fold_unchanged = false` shows whole files in the diff review instead
  of folding the unchanged lines.
- A session restore, such as `:restart`, reopens the diff review instead of
  leaving empty windows.
- A saved review whose base is no longer in the checkout's history, after a
  branch switch or a rebase, starts again from the same revision name instead
  of comparing two branches. When there is nothing to show, the saved review is
  dropped instead of being checked again on every start.
- `:PostillaDiff` reports in one line, so Neovim doesn't ask to press ENTER.
  With no uncommitted changes it suggests `:PostillaDiff <default branch>`
  to review the branch, and sessions that start on their own stay quiet.
- Review buffers keep their names when two repositories have a file with the
  same path, and the files panel is named `postilla://files`.
- Floating windows follow the `winborder` option when it is set, instead of
  always using a rounded border.
- `:PostillaDone` remains the finishing action; `:PostillaExport` now copies
  and saves feedback without clearing the active session.
- Session files use schema version 4, which adds the diff review and the side
  of each comment. Older session files still load.
- Session files no longer store the unused `line`, `scope`, and `fingerprint`
  comment fields. Older session files still load.
- `]r` / `[r` keep comments that start on the same line in the order they
  were written. They compared ids as text, so R10 came before R2.
- A branch review follows the fork point after a rebase onto a newer base,
  instead of comparing against the commit the branch used to start from.
- The files panel uses fixed columns, tints the current file's row, dims
  reviewed files, shows counts of stale comments in the warning colour, and
  marks finished groups.
- The comment window shows the comment's location and key hints in its
  winbar, a placeholder while it is empty, and marks the lines being
  commented in the source window.
- The unified layout pairs removed and added lines by the text they share,
  so changed words are highlighted on the right lines.
- Previews and paths are shortened by screen cells, so wide and multibyte
  characters are never cut in half.
- Leaving the split diff restores the window options it changed, such as
  folds and 'fillchars'.

### Removed

- The `keymap` option. Map `:PostillaComment` and the other commands
  yourself, for example with lazy.nvim's `keys`.
- The migration of `.local-review` state from local-review.nvim.

## v0.2.0 - 2026-08-12

Postilla rename, external state storage, and RevDiff output release.

### Added

- Project-scoped session and output storage below Neovim's state directory.
- Automatic migration of valid `.local-review/session.json` and
  `.local-review/last-review.md` files.
- Collision-resistant project identifiers based on canonical paths.
- RevDiff-compatible line, range, and file-level annotation formatting.
- Session schema fields for annotation scope, ranges, and change types.
- Bottom-split comment editor that keeps the reviewed source visible, with the
  previous floating layout available through configuration.

### Changed

- Renamed the plugin from `local-review.nvim` to `postilla.nvim`.
- Renamed the Lua module to `postilla`, commands to the `Postilla` prefix,
  help to `:help postilla`, and healthcheck to `:checkhealth postilla`.
- Changed `:PostillaDone` output from a custom agent prompt to deterministic
  RevDiff annotation records.
- Made state writes atomic and exposed the active state path in
  `:PostillaStatus`.
- Saving a comment now returns focus to the reviewed buffer in Normal mode.

### Removed

- Project-root state files for new sessions.
- The legacy `local_review` Lua module and `LocalReview` commands.

## v0.1.4 - 2026-05-05

Stability refactor and compact prompt release.

### Added

- Headless Neovim unit tests for prompt, marker, path, and session helpers.
- CI step that runs the unit test suite.

### Changed

- Split the main runtime module into focused modules for paths, location
  capture, markers, prompt generation, session persistence, state, and UI.
- Simplified the generated review prompt to a compact comment list with target
  lines.
- Render multiline review comments as markdown quote blocks in the generated
  prompt.
- Polished README content for plugin users.

## v0.1.3 - 2026-05-05

Review marker preview release.

### Added

- Compact virtual text review markers with comment previews.
- Updated demo screenshot showing the new marker UI.
- Git ignore entry for local `AGENT_CONTEXT.md` handoff files.

### Changed

- Shortened review marker previews to 30 characters.
- Refreshed review markers immediately after editing an existing comment.
- Updated README and vimdoc marker examples.

## v0.1.2 - 2026-05-05

Neovim public polish release.

### Added

- Vim help documentation at `doc/local-review.txt`.
- Healthcheck support with `:checkhealth local_review`.
- README demo screenshot.
- README feature list and clearer dependency fallback notes.
- CI smoke coverage for help tags, help lookup, and healthcheck.

## v0.1.1 - 2026-05-05

Public readiness release.

### Added

- Public-facing README sections for motivation, quick demo, and manual
  verification.
- Stylua formatting configuration.
- GitHub Actions CI for formatting and a headless Neovim smoke test.

### Changed

- Documented Neovim 0.10+ as the supported minimum version.
- Formatted Lua code with Stylua.

## v0.1.0 - 2026-05-05

Initial MVP release.

### Added

- Local review sessions with `:LocalReviewStart`, `:LocalReviewDone`, and
  `:LocalReviewAbort`.
- Multiline floating markdown input for review comments.
- Inline virtual text markers for stored comments.
- Review comment list, edit, and delete commands.
- Markdown prompt generation copied to the system clipboard.
- Backup prompt written to `.local-review/last-review.md`.
- Session backup and restore with `.local-review/session.json`.
- Optional setup with configurable context line count and comment keymap.
