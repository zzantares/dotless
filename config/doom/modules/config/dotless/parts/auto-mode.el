;;; parts/auto-mode.el -*- lexical-binding: t; -*-

;; TODO what's the doom way to configure this?
(add-to-list 'auto-mode-alist '("\\.vim\\(rc\\)?\\'" . vimrc-mode))
(add-to-list 'auto-mode-alist '("\\.nomad\\(?:\\.tftpl\\)?\\'" . hcl-mode))
;; just-mode only claims a basename that *is* justfile, so imported modules
;; (foo.just) and named recipe files (my-file.justfile) open in fundamental.
(add-to-list 'auto-mode-alist '("\\.just\\(?:file\\)?\\'" . just-mode))
