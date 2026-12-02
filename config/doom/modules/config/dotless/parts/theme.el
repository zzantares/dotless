;;; parts/theme.el -*- lexical-binding: t; -*-

;; TODO This should be configurable per profile like have a map or smth
(defvar dotless/dark-theme 'nordic-night)
(defvar dotless/light-theme 'doom-solarized-light)

;; A cons is Doom's (DARK . LIGHT): at startup it reads the desktop's
;; color-scheme off the XDG portal and picks. Only at startup - its
;; `enable-theme' hook then overwrites this with the theme it loaded.
(setopt doom-theme (cons dotless/dark-theme dotless/light-theme))

(defun dotless/apply-appearance (mode &optional reload)
  "Load the theme for MODE, either \"light\" or \"dark\".
With RELOAD, load it again even when it is already enabled.
Called over emacsclient by `appearance-switch'."
  (interactive (list (completing-read "Mode: " '("light" "dark"))))
  (let ((theme (if (equal mode "light") dotless/light-theme dotless/dark-theme)))
    (when (or reload (not (custom-theme-enabled-p theme)))
      ;; Themes and Doom's cursor-colour cache read the selected frame, which
      ;; over emacsclient is the daemon's 0-colour frame: no `cursor' spec
      ;; matches it, so evil paints the defface white over the theme.
      (with-selected-frame (or (seq-find #'display-graphic-p (frame-list))
                               (selected-frame))
        ;; Only ours: `custom-enabled-themes' also holds the face customizations
        ;; Doom re-enables rather than reloads.
        (mapc #'disable-theme
              (seq-intersection custom-enabled-themes
                                (list dotless/dark-theme dotless/light-theme)))
        (load-theme theme t)))))

(defun dotless/reload-appearance ()
  "Load the active theme again, on the selected frame.
A switch made with no graphical frame open resolves the theme against the
daemon's 0-colour frame; this is how the first real frame repairs it."
  (interactive)
  (when (display-graphic-p)
    (cond ((custom-theme-enabled-p dotless/light-theme)
           (dotless/apply-appearance "light" t))
          ((custom-theme-enabled-p dotless/dark-theme)
           (dotless/apply-appearance "dark" t)))))
