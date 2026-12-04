;;; parts/kotlin.el -*- lexical-binding: t; -*-

;; lsp-mode's kotlin client runs its executable with no arguments, so the
;; wrapper has to be the stdio one. `kotlin-lsp' is JetBrains' server, from
;; `toolchains.kotlin'; the default here would be `kotlin-language-server'.
(after! lsp-mode
  (setopt lsp-clients-kotlin-server-executable "kotlin-lsp"))

(after! kotlin-mode
  (add-hook! kotlin-mode (set-fill-column 100)))
