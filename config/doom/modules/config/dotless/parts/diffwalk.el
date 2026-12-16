;;; parts/diffwalk.el -*- lexical-binding: t; -*-

;; `diffwalk' ships from dotless; soft-required so this config still loads on a
;; machine whose flake predates it.
(when (require 'diffwalk-tree nil t)
  ;; `SPC g T': `t' is Doom's git time machine and `V' is nitpick's review
  ;; group, so `T' is what is left under `g' - and it is the tree.
  (map! :leader :prefix "g"
        :desc "Tree of this diff" :m "T" #'diffwalk-tree)

  ;; `nitpick-tree' explains why these need an auxiliary map: treemacs' evil
  ;; state enables motion state, which binds every plain letter to `undefined',
  ;; so the mode map alone is never read.  `r' but not `g': `g' is a prefix in
  ;; motion state, and taking it would cost `gg'.
  (after! treemacs-evil
    (evil-define-key 'treemacs diffwalk-tree-mode-map
      (kbd "d") #'diffwalk-tree-visit-diff
      (kbd "o") #'diffwalk-tree-visit
      (kbd "f") #'diffwalk-tree-toggle-follow
      (kbd "N") #'diffwalk-tree-toggle-narrow
      (kbd "r") #'diffwalk-tree-refresh
      (kbd "q") #'diffwalk-tree-close
      (kbd ">") #'diffwalk-tree-increase-width
      (kbd "<") #'diffwalk-tree-decrease-width
      (kbd "w") #'diffwalk-tree-fit-width))

  ;; The other half of the pair: `l' in the tree steps into the diff, `j' in
  ;; the diff steps back. Magit's own evil state binds `j' itself.
  (after! evil
    (evil-define-key '(normal motion) diffwalk-tree-diff-mode-map
      (kbd "j") #'diffwalk-tree-back)))
