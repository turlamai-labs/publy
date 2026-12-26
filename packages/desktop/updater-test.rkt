#lang racket/base
;; Updater trust-root test: exercise manifest signing, verification, update
;; selection and tamper rejection with a disposable key pair (never the real
;; stable-channel key; the embedded-trust wiring is covered by the feed scripts).
(require rackunit
         glaze/update glaze/signing
         racket/file racket/port
         "update-trust.rkt" "updater.rkt" "version.rkt")

;; Disposable fixture pair, generated once for this test file only.
(define private-pem
  (string-append "-----BEGIN PRIVATE KEY-----\n"
                 "MC4CAQAwBQYDK2VwBCIEIMxPbU2y5g0WQxy/scGgvWijHwFSoC20AufM1o2gbCmu\n"
                 "-----END PRIVATE KEY-----\n"))
(define public-pem
  (string-append "-----BEGIN PUBLIC KEY-----\n"
                 "MCowBQYDK2VwAyEAq5gb1q6RJgTZOvEyb3fE3L+p22U+Nd3S5M47ze+xAkM=\n"
                 "-----END PUBLIC KEY-----\n"))
(define other-private-pem
  (string-append "-----BEGIN PRIVATE KEY-----\n"
                 "MC4CAQAwBQYDK2VwBCIEICW5Odd/LvTJp4yQICmaMz+wiMcdmtTJ/A3nwOmcXPQa\n"
                 "-----END PRIVATE KEY-----\n"))

(define tmp (make-temporary-file "publy-updater-test~a" 'directory))
(define (path-of name) (build-path tmp name))
(dynamic-wind
  void
  (lambda ()
    (call-with-output-file (path-of "private.pem") (lambda (out) (display private-pem out)) #:exists 'error)
    (call-with-output-file (path-of "public.pem") (lambda (out) (display public-pem out)) #:exists 'error)
    (call-with-output-file (path-of "other.pem") (lambda (out) (display other-private-pem out)) #:exists 'error)

    ;; Three dummy installer bodies hashed into signed metadata.
    (define artifacts
      (for/list ([platform '(macos windows linux)] [arch '(arm64 x64 x64)] [pkg-format (quote (dmg msi deb))])
        (define body (make-temporary-file "publy-artifact~a"))
        (call-with-output-file body (lambda (out) (display (format "fixture ~a" platform) out)) #:exists 'truncate)
        (define name (desktop-artifact-name "9.9.9" platform arch))
        (update-artifact platform arch (release-asset-url "9.9.9" name)
                         (sha256-file body) (file-size body) pkg-format (quote ()) #f)))
    (define manifest
      (update-manifest desktop-app-id "9.9.9" 1 'stable "2026-12-24T00:00:00Z" app-version #f #f
                       100 artifacts))

    (define (sign-manifest private)
      (define out (open-output-bytes))
      (write-signed-update-manifest manifest private "fixture-key" out)
      (get-output-bytes out))
    (define signed (sign-manifest (path-of "private.pem")))

    (test-case "signed manifest verifies and exposes all three platforms"
      (define feed (verify-signed-update-manifest (open-input-bytes signed) (path-of "public.pem") #:key-id "fixture-key"))
      (check-equal? (update-manifest-version feed) "9.9.9")
      (check-equal? (length (update-manifest-artifacts feed)) 3)
      (check-equal? (update-manifest-minimum-version feed) app-version))

    (test-case "a tampered payload is rejected"
      (define tampered (bytes-append (subbytes signed 0 40) #"X" (subbytes signed 41)))
      (check-exn exn:fail? (lambda ()
        (verify-signed-update-manifest (open-input-bytes tampered) (path-of "public.pem") #:key-id "fixture-key"))))

    (test-case "a key that does not pair with the verifier is rejected"
      (check-exn exn:fail? (lambda ()
        (verify-signed-update-manifest (open-input-bytes (sign-manifest (path-of "other.pem")))
                                       (path-of "public.pem") #:key-id "fixture-key"))))

    (test-case "selection rules pick the matching platform and skip the current version"
      (define config
        (updater-config desktop-app-id app-version 'stable 'windows 'x64
                        (path-of "public.pem") "fixture-key" 0 desktop-max-artifact-size))
      (define candidate (select-update config (verify-signed-update-manifest (open-input-bytes signed) (path-of "public.pem") #:key-id "fixture-key")))
      (check-pred values candidate)
      (check-equal? (update-artifact-platform (update-candidate-artifact candidate)) 'windows)
      (check-equal? (update-artifact-architecture (update-candidate-artifact candidate)) 'x64)
      (define same-version
        (update-manifest desktop-app-id app-version 1 'stable "2026-12-24T00:00:00Z" app-version #f #f
                         100 artifacts))
      (define same-out (open-output-bytes))
      (write-signed-update-manifest same-version (path-of "private.pem") "fixture-key" same-out)
      (check-false (select-update config
        (verify-signed-update-manifest (open-input-bytes (get-output-bytes same-out))
                                       (path-of "public.pem") #:key-id "fixture-key")))))

  (lambda () (delete-directory/files tmp)))
