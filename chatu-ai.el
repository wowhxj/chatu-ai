;;; chatu-ai.el --- AI diagram generation for chatu  -*- lexical-binding: t -*-

;; Copyright (c) 2024-2026 Randolph Huang

;; Author: Randolph Huang <xiaojianghuang@yahoo.com>
;; URL: https://github.com/kimim/chatu
;; Keywords: multimedia convenience
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (chatu "0"))

;; This file is NOT part of GNU Emacs.

;;; License:

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <http://www.gnu.org/licenses/>.

;;; Commentary:

;; A backend-agnostic AI layer for `chatu' (https://github.com/kimim/chatu).
;;
;; `chatu-ai-maybe-generate' wraps a diagram's "open" action so that,
;; when the source file does not exist yet, `chatu-open' (C-c C-o)
;; first prompts for an optional natural-language description and asks
;; Claude Code to generate the file before opening it.  With a prefix
;; argument (\\[universal-argument] C-c C-o) on an existing file, it
;; instead prompts for a modification instruction and lets Claude Code
;; edit the file in place.  Both paths validate the result and fall
;; back to the original/empty content on failure.
;;
;; This file wires that layer into the two backends that ship with
;; chatu core — drawio and plantuml — by overriding their `-open'
;; functions.  The separate `chatu-excalidraw' package wires it into
;; the Excalidraw backend the same way, via `chatu-ai-maybe-generate'.

;;; Code:

(require 'chatu-common)
(require 'chatu-drawio)
(require 'chatu-plantuml)

(defgroup chatu-ai nil
  "AI diagram generation for chatu."
  :group 'chatu
  :prefix "chatu-ai-")

(defcustom chatu-ai-agents
  '((claude   "claude"   ("-p")             ("--permission-mode" "acceptEdits"))
    (codex    "codex"    ("exec" "--full-auto") ())
    (opencode "opencode" ("run")            ("--dangerously-skip-permissions")))
  "Known headless coding agents and how to invoke them.
Each entry is (SYMBOL PROGRAM BEFORE-ARGS AFTER-ARGS): the command
run for a prompt is PROGRAM, then BEFORE-ARGS, then the prompt string,
then AFTER-ARGS.  BEFORE/AFTER-ARGS split around the prompt because
different CLIs place the non-interactive flag before (Claude's `-p')
or after it.  The default flags let each agent write files without an
interactive approval prompt, which would otherwise hang the headless
process; tune them per your CLI version.  Add your own entry here and
point `chatu-ai-agent' at it to use a different agent."
  ;; ponytail: flags are best-effort per current CLIs (codex `exec
  ;; --full-auto', opencode `run'); adjust here if your version differs.
  :group 'chatu-ai
  :type '(alist :key-type symbol
                :value-type (group string (repeat string) (repeat string))))

(defcustom chatu-ai-agent 'claude
  "Which entry of `chatu-ai-agents' to use for generation/modification."
  :group 'chatu-ai
  :type 'symbol)

(defun chatu-ai--command (prompt)
  "Return the process argument list running the selected agent on PROMPT."
  (let ((spec (or (alist-get chatu-ai-agent chatu-ai-agents)
                  (error "chatu-ai: unknown agent `%s'" chatu-ai-agent))))
    (seq-let (program before after) spec
      (append (list program) before (list prompt) after))))

(defun chatu-ai-maybe-generate
    (input-path empty-content valid-prefix prompt-preamble open-fn)
  "Open INPUT-PATH via OPEN-FN, offering AI generation if it is missing.
When the file does not exist, prompt for an optional description; if
non-empty, generate the file with Claude Code (instructed by
PROMPT-PREAMBLE) and validate the result starts with VALID-PREFIX,
falling back to EMPTY-CONTENT on failure.  An empty description writes
EMPTY-CONTENT directly.

When the file already exists and the command was invoked with a
prefix argument (\\[universal-argument]), prompt for a modification
instruction and let Claude Code edit the existing file, restoring the
original on failure."
  (if (file-exists-p input-path)
      (if current-prefix-arg
          (chatu-ai--modify input-path valid-prefix open-fn)
        (funcall open-fn input-path))
    (make-directory (file-name-directory input-path) t)
    (let ((prompt (string-trim
                   (read-string "AI diagram description (empty to draw yourself): "))))
      (if (string-empty-p prompt)
          (progn
            (with-temp-file input-path
              (insert empty-content))
            (funcall open-fn input-path))
        (chatu-ai--generate input-path prompt empty-content
                            valid-prefix prompt-preamble open-fn)))))

(defun chatu-ai--generate
    (input-path prompt empty-content valid-prefix prompt-preamble open-fn)
  "Generate INPUT-PATH from PROMPT via Claude Code, then open it via OPEN-FN.
PROMPT-PREAMBLE, VALID-PREFIX and EMPTY-CONTENT are as described in
`chatu-ai-maybe-generate'.  Runs asynchronously."
  (message "chatu-ai: generating diagram with AI, will open when ready...")
  (let ((process
         (apply #'start-process "chatu-ai" nil
                (chatu-ai--command
                 (format (concat prompt-preamble "并将结果保存到文件 %s ：%s")
                         input-path prompt)))))
    (set-process-sentinel
     process
     (lambda (_process event)
       (unless (and (string-match-p "finished" event)
                    (file-exists-p input-path)
                    (with-temp-buffer
                      (insert-file-contents input-path)
                      (string-prefix-p valid-prefix (string-trim (buffer-string)))))
         (message "chatu-ai: AI generation failed (%s), opening empty diagram"
                  (string-trim event))
         (with-temp-file input-path
           (insert empty-content)))
       (funcall open-fn input-path)))))

(defun chatu-ai--modify (input-path valid-prefix open-fn)
  "Let Claude Code modify existing INPUT-PATH, then open it via OPEN-FN.
Runs asynchronously; the result must still start with VALID-PREFIX,
otherwise the original content is restored.  An empty instruction just
opens the file."
  (let ((instruction (string-trim
                      (read-string "AI modification instruction (empty to just open): "))))
    (if (string-empty-p instruction)
        (funcall open-fn input-path)
      (let ((original (with-temp-buffer
                        (insert-file-contents input-path)
                        (buffer-string))))
        (message "chatu-ai: modifying diagram with AI, will open when ready...")
        (set-process-sentinel
         (apply #'start-process "chatu-ai" nil
                (chatu-ai--command
                 (format "读取图表文件 %s ，按照以下要求修改它并保存回原文件：%s"
                         input-path instruction)))
         (lambda (_process event)
           (unless (and (string-match-p "finished" event)
                        (file-exists-p input-path)
                        (with-temp-buffer
                          (insert-file-contents input-path)
                          (string-prefix-p valid-prefix (string-trim (buffer-string)))))
             (message "chatu-ai: AI modification failed (%s), restoring original"
                      (string-trim event))
             (let ((coding-system-for-write 'utf-8))
               (with-temp-file input-path
                 (insert original))))
           (funcall open-fn input-path)))))))

;;; drawio backend

(defun chatu-ai--drawio-strip-fallback (orig keyword-plist)
  "Append removal of draw.io's SVG fallback notice to ORIG's script.
draw.io appends a `<switch>' fallback reading \"Text is not SVG -
cannot display\" to exported SVGs; foreignObject-capable renderers
ignore it, but librsvg (used by Emacs for inline images) displays it.
KEYWORD-PLIST contains parameters from the chatu line."
  (let ((script (funcall orig keyword-plist))
        (output-path (plist-get keyword-plist :output-path)))
    (format "%s && sed -i.bak 's|Text is not SVG - cannot display||' %s && rm -f %s.bak"
            script
            (shell-quote-argument output-path)
            (shell-quote-argument output-path))))

(advice-add 'chatu-drawio-script :around
            #'chatu-ai--drawio-strip-fallback)

(defun chatu-ai--drawio-open-file (input-path)
  "Open existing INPUT-PATH in the draw.io desktop app or via chatu."
  (if (eq system-type 'darwin)
      ;; `chatu-common-open-external' does `open -a <executable>' here,
      ;; but the executable found on PATH is homebrew's shell-script
      ;; launcher, which LaunchServices rejects (error -10811); open by
      ;; application name instead.
      (start-process "drawio" nil "open" "-a" "draw.io" input-path)
    (chatu-common-open-external
     (funcall chatu-drawio-executable-func) input-path chatu-drawio-empty)))

;;;###autoload
(defun chatu-ai-drawio-open (keyword-plist)
  "Like `chatu-drawio-open', with AI generation and working macOS open.
KEYWORD-PLIST contains parameters from the chatu line."
  (interactive)
  (let* ((input-path (plist-get keyword-plist :input-path))
         (input-path (file-truename (chatu-common-with-extension input-path "drawio"))))
    (chatu-ai-maybe-generate
     input-path chatu-drawio-empty "<"
     (concat "根据以下描述生成 draw.io 图表"
             "（未压缩的 mxfile XML 格式，.drawio 文件；"
             "如有 drawio-generator 技能可协助生成），")
     #'chatu-ai--drawio-open-file)))

;;;###autoload
(advice-add 'chatu-drawio-open :override #'chatu-ai-drawio-open)

;;; plantuml backend

(defconst chatu-ai-plantuml-empty "@startuml\n@enduml\n"
  "Content of an empty PlantUML file.")

(defun chatu-ai--plantuml-open-file (input-path)
  "Open INPUT-PATH (PlantUML source) in another Emacs window."
  (chatu-common-open-other-window input-path ""))

;;;###autoload
(defun chatu-ai-plantuml-open (keyword-plist)
  "Like `chatu-plantuml-open', with optional AI generation/modification.
KEYWORD-PLIST contains parameters from the chatu line."
  (interactive)
  (let* ((input-path (plist-get keyword-plist :input-path))
         (input-path (chatu-common-with-extension input-path "puml")))
    (chatu-ai-maybe-generate
     input-path chatu-ai-plantuml-empty "@"
     "根据以下描述生成 PlantUML 图表源码（.puml 文件，以 @startuml 等指令开头），"
     #'chatu-ai--plantuml-open-file)))

;;;###autoload
(advice-add 'chatu-plantuml-open :override #'chatu-ai-plantuml-open)

(provide 'chatu-ai)

;;; chatu-ai.el ends here
