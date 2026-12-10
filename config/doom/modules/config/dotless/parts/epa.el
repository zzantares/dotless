;;; parts/epa.el -*- lexical-binding: t; -*-

;; `epa-file-write-region' pops the recipient dialog unless
;; `epa-file-encrypt-to' is already buffer-local, which epa only makes it when
;; it decrypts - so new *.gpg files always ask. Derive the recipient from the
;; keyring instead. No single answer leaves the dialog in place.

(eval-when-compile (require 'epg))
(declare-function epg-list-keys "epg")
(defvar auth-source-gpg-encrypt-to)
(defvar org-crypt-key)

(defun dotless/epa--encrypting-key-p (key)
  "Non-nil when KEY has a live encryption subkey."
  (seq-some (lambda (sub)
              (and (memq 'encrypt (epg-sub-key-capability sub))
                   (not (memq (epg-sub-key-validity sub)
                              '(revoked expired disabled)))))
            (epg-key-sub-key-list key)))

(defun dotless/epa--own-key-p (key)
  "Non-nil when a user id of KEY carries `user-mail-address'."
  (seq-some (lambda (uid)
              (string-match-p (regexp-quote user-mail-address)
                              (or (epg-user-id-string uid) "")))
            (epg-key-user-id-list key)))

(defun dotless/epa-default-recipient ()
  "Fingerprint of the one secret key able to encrypt, or nil.
Several candidates narrow by `user-mail-address'; no key, or still
several, gives nil."
  (require 'epg)
  (let* ((keys (seq-filter #'dotless/epa--encrypting-key-p
                           (ignore-errors
                             (epg-list-keys (epg-make-context) nil t))))
         (keys (if (cdr keys)
                   (seq-filter #'dotless/epa--own-key-p keys)
                 keys)))
    (unless (cdr keys)
      (when-let* ((key (car keys)))
        (epg-sub-key-fingerprint (car (epg-key-sub-key-list key)))))))

(defun dotless/epa-pin-recipient ()
  "Pin this buffer's gpg recipient so that saving does not ask."
  (when (and buffer-file-name
             (string-match-p epa-file-name-regexp buffer-file-name)
             (not (local-variable-p 'epa-file-encrypt-to)))
    (when-let* ((fingerprint (dotless/epa-default-recipient)))
      (setq-local epa-file-encrypt-to (list fingerprint)))))

(add-hook 'before-save-hook #'dotless/epa-pin-recipient)

;; auth-source writes authinfo.gpg from a temp buffer and org-crypt encrypts
;; entry bodies, so the hook above never sees either. Both default to
;; symmetric encryption.
(after! auth-source
  (when-let* ((fingerprint (dotless/epa-default-recipient)))
    (setq auth-source-gpg-encrypt-to (list fingerprint))))

(after! org-crypt
  (when-let* ((fingerprint (dotless/epa-default-recipient)))
    (setq org-crypt-key fingerprint)))
