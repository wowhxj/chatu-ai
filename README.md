# chatu-ai

A backend-agnostic **AI diagram layer** for
[chatu](https://github.com/kimim/chatu). It hooks into chatu's
"open" action (`C-c C-o` on a `#+chatu:` line) so you can generate a
diagram from a natural-language description, or modify an existing one,
using [Claude Code](https://docs.claude.com/en/docs/claude-code) —
without leaving Emacs.

This package was factored out of
[chatu-excalidraw](https://github.com/wowhxj/chatu-excalidraw): the AI
generation flow turned out to be independent of any single backend, so
it lives here and can serve drawio, plantuml, excalidraw, and future
backends alike.

## What it does

For the two backends that ship with chatu core — **drawio** and
**plantuml** — this package overrides their open command so that:

- **`C-c C-o`** on a `#+chatu:` line whose source file does not exist
  yet prompts for an optional description. Non-empty → Claude Code
  generates the diagram file, then it opens. Empty → an empty diagram
  is created, as before.
- **`C-u C-c C-o`** on an existing source file prompts for a
  modification instruction and lets Claude Code edit the file in
  place; the original is restored if the result is invalid.

The `chatu-excalidraw` package wires the excalidraw backend into the
same flow via the public entry point `chatu-ai-maybe-generate`.

Generation and modification run asynchronously — Emacs stays
responsive and the file opens when Claude Code finishes. The result is
validated (JSON `{` for excalidraw, XML `<` for drawio, `@` for
plantuml); on failure it falls back to the previous/empty content, so
a bad run never corrupts your diagram.

For drawio this package also:
- opens `.drawio` files on macOS via `open -a draw.io` (the executable
  found on `PATH` is homebrew's shell-script launcher, which
  LaunchServices rejects with error `-10811`), and
- strips draw.io's `Text is not SVG - cannot display` fallback notice
  from exported SVGs, which librsvg (used for Emacs inline images)
  would otherwise render as visible text.

## Requirements

- Emacs 29.1+
- [chatu](https://github.com/kimim/chatu)
- A headless coding-agent CLI on your `PATH` — [`claude`](https://docs.claude.com/en/docs/claude-code)
  (default), `codex`, or `opencode`; select via `chatu-ai-agent`, or
  add your own to `chatu-ai-agents`. Skills such as
  `excalidraw-diagram-generator` / `drawio-generator`, if installed,
  are used by the generation prompts.

## Install

With `package-vc`:

```elisp
(package-vc-install
 '(chatu-ai :url "https://github.com/wowhxj/chatu-ai"))
(require 'chatu-ai)
```

With `use-package` + `:vc` (Emacs 30+):

```elisp
(use-package chatu-ai
  :vc (:url "https://github.com/wowhxj/chatu-ai")
  :after chatu
  ;; pick your agent (a symbol, not a string); claude is the default
  :custom (chatu-ai-agent 'claude))
```

## Customization

Select the agent by setting `chatu-ai-agent` to a **symbol** (a quoted
name, not a string):

```elisp
(setq chatu-ai-agent 'claude)   ; or 'codex, or 'opencode
```

Note the leading quote: `'claude` is right, `"claude"` is wrong — the
value is looked up as a symbol key in `chatu-ai-agents`, so a string
raises `unknown agent`.

| Variable | Default | Meaning |
|---|---|---|
| `chatu-ai-agent` | `claude` | Which entry of `chatu-ai-agents` to invoke. Ships with `claude`, `codex`, `opencode`. |
| `chatu-ai-agents` | see below | Alist of known headless agents: `(SYMBOL PROGRAM BEFORE-ARGS AFTER-ARGS)`. The command run for a prompt is PROGRAM, then BEFORE-ARGS, the prompt string, then AFTER-ARGS. |

The three shipped agents:

```elisp
'((claude   "claude"   ("-p")                 ("--permission-mode" "acceptEdits"))
  (codex    "codex"    ("exec" "--full-auto") ())
  (opencode "opencode" ("run")                ()))
```

BEFORE/AFTER-ARGS split around the prompt because different CLIs put
their non-interactive flag before (Claude's `-p`) or after it. The
default flags let each agent write files without an interactive
approval prompt (which would hang the headless run) — tune them for
your CLI version. To use a different agent, add an entry and point
`chatu-ai-agent` at it:

```elisp
(add-to-list 'chatu-ai-agents
             '(mycli "my-agent" ("--print") ("--yes")))
(setq chatu-ai-agent 'mycli)
```

## Using it from another backend

`chatu-ai-maybe-generate` is the whole public API:

```elisp
(chatu-ai-maybe-generate
 input-path      ; the source file to generate/open
 empty-content   ; string written when there is no description
 valid-prefix    ; the result must start with this (e.g. "{" / "<" / "@")
 prompt-preamble ; instruction prefix for Claude Code
 open-fn)        ; (funcall open-fn input-path) to open the file
```

See `chatu-ai-drawio-open` / `chatu-ai-plantuml-open` in `chatu-ai.el`
for worked examples.

## License

GPL-3.0-or-later.
