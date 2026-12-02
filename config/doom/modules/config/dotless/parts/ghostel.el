;;; parts/ghostel.el -*- lexical-binding: t; -*-

;; The only terminal: Doom's `:term (ghostel +everywhere)' and claude-code-ide.
(after! ghostel
  ;; Nix ships ghostel-module.so in the package dir, which is also where the
  ;; download would land - read-only. Report it missing instead of offering one.
  (setopt ghostel-module-auto-install nil)

  ;; The 5 MB default is ~5000 rows at 80 columns, fewer in a 90-column side
  ;; window. A long Claude session outruns it.
  (setopt ghostel-max-scrollback (* 20 1024 1024))

  ;; `0' is the one key Doom's vterm module bound that ghostel's does not;
  ;; evil-ghostel remaps `^' and `$' but leaves `0' vanilla. The `g' keys reach
  ;; ghostel's own file:line detection, which replaces compilation-shell.
  (map! :map ghostel-mode-map
        :n "0" #'evil-ghostel-first-non-blank
        :prefix "g"
        :n "." #'ghostel-next-hyperlink
        :n "," #'ghostel-previous-hyperlink
        :n "f" #'ghostel-find-file-at-point))

;; C-u SPC o t errors: upstream reads `buffer-name' where the dlet bound
;; `ghostel-buffer-name'. Fixed in doomemacs/modules 093669bd0. Drop this once
;; Doom core's sources/doom+ submodule pin reaches it.
(defadvice! zz/ghostel-toggle-respawn-a (fn &optional arg)
  "Kill the popup for this project, then toggle."
  :around #'+ghostel/toggle
  (when arg
    (dlet ((default-directory (or (doom-project-root) default-directory)))
      (let* ((name (+ghostel--buffer-name "doom:" "-popup" t))
             (buffer (get-buffer name))
             (window (get-buffer-window name)))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (when (window-live-p window) (delete-window window)))))
  (funcall fn nil))

;; Doom exempts vterm-mode from corfu and has no ghostel entry. Not a live
;; popup today (ghostel remaps self-insert-command, which corfu-auto matches
;; on), but ghostel-line-mode edits input as real buffer text, where it would.
(after! corfu
  (when (eq (caar global-corfu-modes) 'not)
    (setf (car global-corfu-modes)
          (append (car global-corfu-modes) '(ghostel-mode)))))

;; Marks a terminal buffer, claude-code-ide's included. `setq-hook!' and not
;; `setopt': the latter writes the global default, so the old vterm version of
;; this painted every buffer's cursor the moment one terminal opened.
;; Functions, not colour names: evil calls them on every cursor refresh, so
;; they follow the theme. Hardcoded cornsilk was invisible on a light one.
(defun dotless/ghostel-normal-cursor-fn ()
  "Colour the cursor for `evil-normal-state' in a terminal buffer."
  (evil-set-cursor-color (face-foreground 'warning nil t)))

(defun dotless/ghostel-insert-cursor-fn ()
  "Colour the cursor for `evil-insert-state' in a terminal buffer."
  (evil-set-cursor-color (face-foreground 'error nil t)))

(setq-hook! 'ghostel-mode-hook
  evil-normal-state-cursor '(box dotless/ghostel-normal-cursor-fn)
  evil-insert-state-cursor '(box dotless/ghostel-insert-cursor-fn))
