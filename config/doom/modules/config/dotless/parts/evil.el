;;; parts/evil.el -*- lexical-binding: t; -*-

(setopt evil-snipe-scope 'visible)

(after! evil
  (defun zz/scroll-line-to-quarter ()
    "Scrolls windows so that the current line ends at roughly ~25% of the window."
    (interactive)
    (evil-scroll-line-to-top (- (line-number-at-pos) 13))
    (evil-next-visual-line 13))

  (map! :nv "h" #'evil-previous-line)
  (map! :nv "k" #'evil-next-line)
  (map! :nv "j" #'evil-backward-char)
  (map! :nv "l" #'evil-forward-char)
  (map! :prefix "g" :nv "b" #'evil-buffer)
  (map! :m "j" #'evil-backward-char)
  (map! :m "l" #'evil-forward-char)
  (map! :m "k" #'evil-next-line)
  (map! :m "h" #'evil-previous-line)
  (map! :g "M-h" #'drag-stuff-up)
  (map! :g "M-k" #'drag-stuff-down)
  (map! :g "M-K" #'kill-sentence)
  (map! :g "M-H" #'mark-paragraph)
  (map! :v "v" #'er/expand-region)
  (map! :v "V" #'er/contract-region)
  (map! :prefix "g" :m "o" (lambda ()
                             (interactive)
                             (let ((current-prefix-arg 1))
                               (call-interactively #'evil-avy-goto-char-2))))
  (map! :prefix "g" :m "/" (lambda ()
                             (interactive)
                             (let ((current-prefix-arg 1))
                               (call-interactively #'evil-avy-goto-char-timer))))
  (map! :prefix "C-x" :gi "C-l" :desc "Complete next line" #'evil-complete-previous-line)
  (map! :prefix "C-x" :gi "C-p" :desc "Complete nearest preceding word" #'evil-complete-previous)
  (map! :prefix "C-x" :gi "C-n" :desc "Complete nearest next word" #'evil-complete-next)
  (map! :prefix "C-x" :gi "M-l" :desc "Company next line" #'+company/whole-lines)
  (map! :prefix "z" :nv "v" #'zz/scroll-line-to-quarter)
  (map! :leader :prefix "w" :desc "Delete other windows" :nv "O" #'delete-other-windows)
  (map! :leader :prefix "w" :desc "Maximize this window" :nv "o" #'doom/window-maximize-buffer)
  (map! :leader :prefix "w" :desc "Enlarge the current window" :nv "e" #'doom/window-enlargen)
  (map! :leader :prefix "w" :desc "Maximize window horizontally" :nv "S" #'doom/window-maximize-horizontally)
  (map! :leader :prefix "w" :desc "Maximize window vertically" :nv "V" #'doom/window-maximize-vertically)
  (map! :leader :prefix "o" :desc "Open psql client repl" :nv "P" #'sql-postgres)
  ;; In `evil-window-map', not under a `C-w' prefix in normal state: treemacs
  ;; and magit run in states that enable motion only, where a normal-state
  ;; binding never fires and `C-w j' falls back to vanilla evil - down, not
  ;; left. `C-w' is the one window prefix every state reaches this map by.
  (map! :map evil-window-map
        "O" #'delete-other-windows
        "o" #'doom/window-maximize-buffer
        "u" #'winner-undo
        "e" #'doom/window-enlargen
        "s" #'+evil/window-split-and-follow
        "v" #'+evil/window-vsplit-and-follow
        "S" #'doom/window-maximize-horizontally
        "V" #'doom/window-maximize-vertically
        "h" #'evil-window-up
        "k" #'evil-window-down
        "j" #'evil-window-left
        "l" #'evil-window-right
        "H" #'+evil/window-move-up
        "K" #'+evil/window-move-down
        "J" #'+evil/window-move-left
        "L" #'+evil/window-move-right
        "C-h" #'evil-window-up
        "C-k" #'evil-window-down
        "C-j" #'evil-window-left
        "C-l" #'evil-window-right
        "C-S-h" #'evil-window-move-very-top
        "C-S-k" #'evil-window-move-very-bottom
        "C-S-j" #'evil-window-move-far-left
        "C-S-l" #'evil-window-move-far-right)
  (map! :prefix "C-t" :desc "New workspace" :nv "c" #'+workspace/new)
  (map! :prefix "C-t" :desc "Delete workspace" :nv "x" #'+workspace/kill)
  (map! :prefix "C-t" :desc "Next workspace" :nv "n" #'+workspace/switch-right)
  (map! :prefix "C-t" :desc "Previous workspace" :nv "p" #'+workspace/switch-left)
  (map! :prefix "C-t" :desc "Switch to workspace" :nv "T" #'+workspace/switch-to)
  (map! :prefix "C-t" :desc "Switch to workspace" :nv "t" #'+workspace/other)
  (map! :prefix "g" :desc "Switch to other workspace" :nv "t" #'+workspace/other)
  (map! :prefix "C-t" :desc "Load workspace from file" :nv "L" #'+workspace/load)
  (map! :prefix "C-t" :desc "List workspaces" :nv "l" #'+workspace/switch-to)
  (map! :prefix "C-t" :desc "List workspaces" :nv "R" #'+workspace/restore-last-session)
  (map! :prefix "C-t" :desc "Rename workspace" :nv "r" #'+workspace/rename)
  (map! :prefix "C-t" :desc "Rename workspace" :nv "," #'+workspace/rename)
  (map! :prefix "C-t" :desc "New workspace" :nv "C-c" #'+workspace/new)
  (map! :prefix "C-t" :desc "Delete workspace" :nv "C-x" #'+workspace/kill)
  (map! :prefix "C-t" :desc "Next workspace" :nv "C-n" #'+workspace/switch-right)
  (map! :prefix "C-t" :desc "Previous workspace" :nv "C-p" #'+workspace/switch-left)
  (map! :prefix "C-t" :desc "Switch to other workspace" :nv "C-t" #'+workspace/other)
  (map! :prefix "C-t" :desc "Load workspace from file" :nv "C-L" #'+workspace/load)
  (map! :prefix "C-t" :desc "List workspaces" :nv "C-l" #'+workspace/switch-to)
  (map! :prefix "C-t" :desc "List workspaces" :nv "C-R" #'+workspace/restore-last-session)
  (map! :prefix "C-t" :desc "Rename workspace" :nv "C-r" #'+workspace/rename)
  (map! :prefix "C-t" :desc "Rename workspace" :nv "C-," #'+workspace/rename)
  (map! :prefix "C-t" :desc "Switch to 1st workspace" :nv "1" #'+workspace/switch-to-0)
  (map! :prefix "C-t" :desc "Switch to 2nd workspace" :nv "2" #'+workspace/switch-to-1)
  (map! :prefix "C-t" :desc "Switch to 3rd workspace" :nv "3" #'+workspace/switch-to-2)
  (map! :prefix "C-t" :desc "Switch to 4th workspace" :nv "4" #'+workspace/switch-to-3)
  (map! :prefix "C-t" :desc "Switch to 5th workspace" :nv "5" #'+workspace/switch-to-4)
  (map! :prefix "C-t" :desc "Switch to 6th workspace" :nv "6" #'+workspace/switch-to-5)
  (map! :prefix "C-t" :desc "Switch to 7th workspace" :nv "7" #'+workspace/switch-to-6)
  (map! :prefix "C-t" :desc "Switch to 8th workspace" :nv "8" #'+workspace/switch-to-7)
  (map! :prefix "C-t" :desc "Switch to 9th workspace" :nv "9" #'+workspace/switch-to-8)
  (map! :prefix "C-t" :desc "Switch to final workspace" :nv "0" #'+workspace/switch-to-final)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "New workspace" :nv "c" #'+workspace/new)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "Delete workspace" :nv "x" #'+workspace/kill)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "Next workspace" :nv "n" #'+workspace/switch-right)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "Previous workspace" :nv "p" #'+workspace/switch-left)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "Load workspace from file" :nv "L" #'+workspace/load)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "List workspaces" :nv "l" #'+workspace/switch-to)
  (map! :map doom-leader-workspace-map :leader :prefix "TAB" :desc "Rename workspace" :nv "," #'+workspace/rename)
  (map! :map messages-buffer-mode-map :nv "q" #'evil-force-normal-state)
  (map! :leader :prefix "l" :desc "Claude Code" :nv "c" #'claude-code-ide-menu)
  (map! :leader :prefix "o" (:prefix "a" :desc "Open agenda file" :m "f" #'org-cycle-agenda-files)))
