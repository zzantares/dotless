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

;; Marks a terminal buffer, claude-code-ide's included. `setq-hook!' and not
;; `setopt': the latter writes the global default, so the old vterm version of
;; this painted every buffer's cursor the moment one terminal opened.
(setq-hook! 'ghostel-mode-hook
  evil-normal-state-cursor '(box "cornsilk")
  evil-insert-state-cursor '(box "DarkGoldenrod"))
