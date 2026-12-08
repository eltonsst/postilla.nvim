# postilla.nvim

[![CI](https://github.com/eltonsst/postilla.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/eltonsst/postilla.nvim/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io/)

Review the code your agent wrote the way you'd review a pull request, without
leaving Neovim and without opening one.

You read the diff, leave comments on lines, ranges or whole files, and when
you're done Postilla copies the feedback to your clipboard in a format agents
understand. Paste it back into Claude Code, Codex or whatever you use, and
keep going.

![A diff review: the files panel, the old version next to the working file, and a comment being written](assets/review-split.png)

Your files are never touched. Comments live in Neovim's state directory, so
there is nothing to clean up or add to `.gitignore`.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "eltonsst/postilla.nvim",
  lazy = false,
  keys = {
    { "<leader>rc", ":PostillaComment<CR>", mode = { "n", "x" }, desc = "Postilla comment" },
    { "]r", "<cmd>PostillaNext<CR>", desc = "Next Postilla comment" },
    { "[r", "<cmd>PostillaPrev<CR>", desc = "Previous Postilla comment" },
  },
}
```

There are no keymap options; map the commands you use. `lazy = false` keeps
the commands around from startup and lets Postilla reopen a diff review after
`:restart`. `setup()` is optional.

## A review in a minute

Put the cursor on a line, or select a few, and press `<leader>rc`. A small
editor opens at the bottom while the code stays in view. Write what you want
changed and press `<C-s>` to save (`<Esc>` cancels).

The comment shows up in a box under the lines it's about:

```text
╭─ ◆ R2  lines 80-84 · added ────────────────────╮
│ This section is too long; split the parsing    │
│ from the validation.                           │
╰───────────────────────────── :PostillaEdit R2 ─╯
```

Some feedback isn't about any line in particular ("add a test for the expired
window"). Use `:PostillaCommentFile` for that.

Jump between comments with `]r` and `[r`, check everything with
`:PostillaPreview`, and finish with `:PostillaDone`. The review is now in
your clipboard.

The `R1`, `R2`… ids are just handles for you: `:PostillaEdit R2`,
`:PostillaDelete R2`. They don't end up in the export.

## Reviewing a diff

Most of the time you want to see what the agent changed, not hunt for it.
`:PostillaDiff` opens a tab with every file that changed since the last
commit: a files panel, the old version on the left (read-only) and the
working file on the right, which you can still edit, with your LSP.

To review a whole branch like a pull request:

```vim
:PostillaDiff main
```

This compares against the commit where your branch forked from `main`, plus
whatever you haven't committed yet. Commits that landed on `main` afterwards
stay out of the way. (That's like `git diff main...` with your working tree,
and it's not the same as `revdiff main`, which compares with the tip of
`main`.) The review keeps that starting point while you work, and picks a new
one if you switch branches or rebase.

### The files panel

Files are grouped into Implementation, Tests, Documentation and Generated, in
the order worth reading them. Postilla guesses from the path and from headers
like Go's `// Code generated ... DO NOT EDIT.`, and you can override it in
`.gitattributes`:

```gitattributes
internal/legacy/**   review-generated
scripts/check.sh     review-test
```

| Key | Action |
| --- | --- |
| `<CR>`, `o`, double-click | Open the file, or fold a group |
| `r` | Mark the file reviewed (cleared again if it changes) |
| `H` | Hide reviewed files |
| `R` | Reload the list |
| `q` | Close the review |
| `g?` | Show all keys |

`:PostillaPanel` hides the panel when you want the space.

### Split or unified

`:PostillaLayout` switches between the side-by-side view and a single column
with removed lines above added ones and changed words highlighted:

![The unified layout with word-level highlights and a comment box under a range](assets/review-unified.png)

The unified view is a picture of the diff, so a few keys reach through to the
real file: `K` for LSP docs, `gf` to open the working file at that line, and
`]c` / `[c` to move between changes. Unchanged regions are folded in both
layouts.

Comments work the same in both. A comment on the old side is about deleted
code, one on the new side about added or unchanged code.

## What the agent gets

The output uses the [revdiff](https://revdiff.com/docs) annotation format, so
anything that reads revdiff output reads this too:

```markdown
## internal/ratelimit/limiter.go:26-31 (+)
Keys are never removed, so `seen` grows with every user we
ever see. Drop a key once its window is empty.

## internal/ratelimit/limiter_test.go (file-level)
Add a test where the window expires and requests pass again.

## internal/server/handler.go:21 (-)
Keep this message; don't send internal errors to the client.
```

`(+)` is an added or changed line, `(-)` a deleted one (numbered as in the
old version), `( )` an unchanged one, and `(file-level)` the whole file.

`:PostillaPreview` shows exactly this before you send it, and `<CR>` on a
record jumps to its code:

![The preview of the exported feedback under a file with a comment box](assets/review-export.png)

## Comments that survive

Close Neovim mid-review and nothing is lost: `:PostillaStart` (or simply your
next comment) brings the session back. Comments follow their code when lines
move. If the code under a comment changes, the comment is marked `⚠` and the
export is blocked until you delete it and comment again, so the agent never
gets feedback about code that isn't there anymore.

## Commands

| Command | |
| --- | --- |
| `:PostillaComment` | Comment on the line or selection |
| `:PostillaCommentFile` | Comment on the whole file |
| `:PostillaNext` / `:PostillaPrev` | Jump between comments |
| `:PostillaEdit R1` / `:PostillaDelete R1` | Change or remove a comment |
| `:PostillaList` | Comments in the quickfix list |
| `:PostillaPreview` | See the feedback before sending it |
| `:PostillaExport` | Copy the feedback and keep reviewing |
| `:PostillaDone` | Copy the feedback and end the review |
| `:PostillaAbort` | Throw the review away |
| `:PostillaStart` / `:PostillaStatus` | Start or restore a review / show where it stands |
| `:PostillaDiff [revision]` | Review the changes against `HEAD` or a revision |
| `:PostillaDiffClose` | Close the diff review |
| `:PostillaNextFile` / `:PostillaPrevFile` | Move between changed files |
| `:PostillaReviewed` | Mark the file reviewed and move on |
| `:PostillaPanel` | Show or hide the files panel |
| `:PostillaLayout [split\|unified]` | Switch the diff layout |

## Configuration

The defaults:

```lua
require("postilla").setup({
  context_lines = 5,          -- lines kept around a comment to find it again
  icons = {},                 -- replace any symbol, see :help postilla-setup
  state_dir = nil,            -- defaults to stdpath("state")/postilla
  marker = {
    style = "virtual_line",   -- a box under the lines, or "eol" for a short label
    max_lines = 5,            -- lines of comment a box shows
  },
  comment_window = {
    layout = "bottom",        -- or "float"
    height = 10,
    width = 80,               -- float only
  },
  diff = {
    base = "HEAD",            -- what :PostillaDiff compares with
    layout = "split",         -- or "unified"
    panel_width = 40,         -- columns, or a fraction of the screen below 1
    group_files = true,       -- false for one flat list
    fold_unchanged = true,
  },
})
```

Colours come from your colorscheme. Every highlight group is listed in
`:help postilla-highlights` if you want to change one:

```lua
vim.api.nvim_set_hl(0, "PostillaCard", { bg = "#20242c" })
```

Floating windows follow your `winborder` option. The file-type icons in the
panel appear when [mini.icons](https://github.com/nvim-mini/mini.nvim) or
[nvim-web-devicons](https://github.com/nvim-tree/nvim-web-devicons) is
installed.

## Requirements

- Neovim 0.10 or newer
- Git, for project-relative paths and for `:PostillaDiff`
- A clipboard provider, for `:PostillaDone`

`:checkhealth postilla` checks all three. The full manual is in
`:help postilla`.

## What it doesn't do

Postilla is for reviewing what an agent wrote and telling it what to change.
It doesn't stage, commit or merge anything, and it doesn't talk to GitHub.

## License

[MIT](LICENSE)
