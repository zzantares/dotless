;;; parts/diffwalk.el -*- lexical-binding: t; -*-

;; `diffwalk' ships from dotless; soft-required so this config still loads on a
;; machine whose flake predates it.
(when (require 'diffwalk nil t)
  ;; `c' in a tree, and the tint behind a file's name; a second feature, and
  ;; nix ships no autoloads.
  (when (require 'diffwalk-heatmap nil t)
    (diffwalk-heatmap-mode 1))

  ;; `SPC g T': `t' is Doom's git time machine and `V' is nitpick's review
  ;; group, so `T' is what is left under `g' - and it is the tree.
  (map! :leader :prefix "g"
        :desc "Tree of this diff" :m "T" #'diffwalk)

  ;; `nitpick-tree' explains why these need an auxiliary map: treemacs' evil
  ;; state enables motion state, which binds every plain letter to `undefined',
  ;; so the mode map alone is never read.  `r' but not `g': `g' is a prefix in
  ;; motion state, and taking it would cost `gg'.
  (after! treemacs-evil
    (evil-define-key 'treemacs diffwalk-mode-map
      (kbd "d") #'diffwalk-visit-diff
      (kbd "o") #'diffwalk-visit
      ;; The other version, where the source names two - a review's base
      ;; blob. On a tree of the worktree alone it says so and stops.
      (kbd "O") #'diffwalk-visit-other
      (kbd "f") #'diffwalk-toggle-follow
      (kbd "N") #'diffwalk-toggle-narrow
      (kbd "r") #'diffwalk-refresh
      (kbd "q") #'diffwalk-close
      (kbd ">") #'diffwalk-increase-width
      (kbd "<") #'diffwalk-decrease-width
      (kbd "w") #'diffwalk-fit-width))

  ;; The other half of the pair: `l' in the tree steps into the diff, `j' in
  ;; the diff steps back. Magit's own evil state binds `j' itself.
  (after! evil
    (evil-define-key '(normal motion) diffwalk-diff-mode-map
      (kbd "j") #'diffwalk-back)))
