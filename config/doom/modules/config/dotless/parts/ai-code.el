;;; parts/ai-code.el -*- lexical-binding: t; -*-

(after! ai-code
  (setopt ai-code-backends-infra-terminal-backend 'ghostel
          ;; The Emacs MCP server is what lets either agent read unsaved
          ;; buffers, imenu symbols and diagnostics.
          ai-code-mcp-agent-enabled-backends '(codex claude-code)
          ;; Assemble the prompt in a buffer first, so a region question can be
          ;; edited before it is sent.
          ai-code-use-compose-buffer t
          ;; Default is `user-emacs-directory', which under Doom is the clone
          ;; `boom upgrade' replaces.
          ai-code-backends-history-file
          (expand-file-name "ai-code-backends-history.el" doom-cache-dir))

  ;; Not a `setopt': it also applies the backend and records it as the MRU one.
  (ai-code-set-backend 'codex)

  (defun zz/ai-code-toggle ()
    "Hide the session window from inside it, show it from anywhere else."
    (interactive)
    (let ((current-prefix-arg '(4)))
      (call-interactively #'ai-code-cli-switch-to-buffer-or-hide)))

  (map! :leader :prefix "l" :desc "AI Code menu" :nv "a" #'ai-code-menu)
  (map! :leader :prefix "l" :desc "Ask about region" :nv "q" #'ai-code-ask-question)
  (map! :leader :prefix "l" :desc "Explain region" :nv "x" #'ai-code-explain)
  (map! :leader :prefix "l" :desc "Change code at region" :nv "C" #'ai-code-code-change)
  (map! :leader :prefix "l" :desc "Insert into session" :nv "i" #'ai-code-insert-menu)
  (map! :leader :prefix "l" :desc "Toggle AI Code window" :nv "z" #'zz/ai-code-toggle)
  (map! :leader :prefix "l" :desc "Switch AI Code backend" :nv "s" #'ai-code-select-backend))
