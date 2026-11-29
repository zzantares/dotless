;;; parts/compile.el -*- lexical-binding: t; -*-

;; `ghostel-compile-view-mode' parents `compilation-mode-map', so one binding
;; serves stock compile buffers and the PTY ones +everywhere routes through it.
;; Was on `compilation-shell-minor-mode-map', which nothing enables any more.
(after! compile
  (map! :map (compilation-mode-map compilation-minor-mode-map)
        :prefix "g" :n "." #'compilation-next-error-function))
