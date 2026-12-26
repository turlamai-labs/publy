#lang racket/base
(require glaze glaze/update (only-in net/url-connect current-https-protocol) openssl racket/file racket/match racket/path
         (only-in racket/string string-prefix?)
         "deadline.rkt" "update-trust.rkt" "version.rkt")
(provide make-update-routes desktop-artifact-name eligible-candidate release-asset-url desktop-max-artifact-size desktop-manifest-url)

(define desktop-manifest-url "https://publy.jrtx.site/desktop/update-manifest.json")
(define desktop-max-artifact-size (* 150 1024 1024))
(define github-release-base "https://github.com/turlamai-labs/publy/releases/download")
;; dl.jrtx.site is a Cloudflare worker in front of the GitHub release: the
;; same file, served from a node that is reachable from mainland China.
;; The installer is fetched from there first; GitHub remains the fallback.
;; Nothing about trust changes, because the size and SHA-256 that glaze
;; verifies come from the signed manifest whichever host delivered the file.
(define edge-release-base "https://dl.jrtx.site/turlamai-labs/publy/releases/download")
(define (extension platform arch)
  (match (list platform arch)
    ['(macos arm64) 'dmg]
    ['(windows x64) 'msi]
    ['(linux x64) 'deb]
    [_ #f]))
(define (desktop-artifact-name version platform arch)
  (define ext (extension platform arch))
  (and ext (format "publy-desktop-~a-~a-~a.~a" version platform arch ext)))
(define (release-asset-url version filename)
  (format "https://github.com/turlamai-labs/publy/releases/download/desktop-v~a/~a" version filename))

;; The same candidate with the installer URL moved to the download edge.
;; Only GitHub release asset URLs are moved; any other URL is kept as is.
(define (candidate-on-edge candidate)
  (define artifact (update-candidate-artifact candidate))
  (struct-copy update-candidate candidate
    [artifact (struct-copy update-artifact artifact
                 [url (if (string-prefix? (update-artifact-url artifact) github-release-base)
                          (string-append edge-release-base
                                         (substring (update-artifact-url artifact)
                                                    (string-length github-release-base)))
                          (update-artifact-url artifact))])]))

;; Downloads through the edge and falls back to GitHub when the edge
;; cannot deliver the file. glaze stages the transfer and places the file
;; atomically, so a failed attempt leaves the destination untouched.
(define (download-update-via-edge config candidate destination)
  (with-handlers ([exn:fail? (lambda (_) (download-update config candidate destination))])
    (download-update config (candidate-on-edge candidate) destination)))

(define (eligible-candidate config manifest)
  (define candidate (select-update config manifest))
  (when candidate
    (define artifact (update-candidate-artifact candidate))
    (define version (update-manifest-version manifest))
    (define platform (update-artifact-platform artifact))
    (define arch (update-artifact-architecture artifact))
    (define filename (desktop-artifact-name version platform arch))
    (unless (and filename (regexp-match? #px"^[0-9]+[.][0-9]+[.][0-9]+$" version)
                 (equal? (update-artifact-url artifact) (release-asset-url version filename))
                 (eq? (update-artifact-installer artifact) (extension platform arch))
                 (<= 1 (update-artifact-size artifact) desktop-max-artifact-size))
      (error 'updater "Invalid signed Publy installer metadata")))
  candidate)

(define (make-update-routes)
  (define platform (case (system-type 'os) [(macosx) 'macos] [(windows) 'windows] [else 'linux]))
  (define arch (if (regexp-match? #rx"arm64|aarch64" (symbol->string (system-type 'target-machine)))
                   'arm64 'x64))
  (define enabled? (and update-public-key-pem update-key-id (extension platform arch) #t))
  (define (state status) (hasheq 'status status))
  (define lock (make-semaphore 1))
  (define (with-verified-feed request timeout)
    (cond
      [(not enabled?) (state "disabled")]
      [else
       (call-with-semaphore
        lock
        (lambda ()
          (with-handlers ([exn:fail? (lambda (_) (state "unavailable"))])
            (call-with-embedded-update-key
             (lambda (public)
               (call-with-deadline
                timeout
                (lambda ()
                  (parameterize ([current-https-protocol (ssl-secure-client-context)])
                    (define config (updater-config desktop-app-id app-version 'stable platform arch public update-key-id 0 desktop-max-artifact-size))
                    (define manifest (fetch-update-manifest desktop-manifest-url public #:key-id update-key-id))
                    (request config (eligible-candidate config manifest)))))))))
        (lambda () (state "busy")))]))
  (define-api-routes routes
    [(POST "api/update-enabled" #:permission 'update:use)
     (updateEnabled)
     (hasheq 'enabled enabled?)]
    [(POST "api/update-check" #:permission 'update:use)
     (updateCheck)
     (with-verified-feed
      (lambda (_config candidate)
        (if candidate
            (hasheq 'status "available" 'version (update-manifest-version (update-candidate-manifest candidate)))
            (state "current")))
      15)]
    [(POST "api/update-download" #:permission 'update:use)
     (updateDownload [version GString])
     (define location #f)
     (define completed? #f)
     (dynamic-wind
       void
       (lambda ()
         (with-verified-feed
          (lambda (config candidate)
            (cond
              [(and candidate (equal? version (update-manifest-version (update-candidate-manifest candidate))))
               (define root (build-path (find-system-path 'home-dir) "Downloads"))
               (make-directory* root)
               (set! location (make-temporary-file "Publy-update~a" 'directory root))
               (define destination (build-path location (desktop-artifact-name version platform arch)))
               (download-update-via-edge config candidate destination)
               (set! completed? #t)
               (hasheq 'status "downloaded" 'path (path->string destination))]
              [else (state "changed")]))
          90))
       (lambda ()
         (when (and location (not completed?) (directory-exists? location))
           (delete-directory/files location))))])
  routes)

(module+ test
  (require rackunit)
  (define test-version "0.2.0")
  (define filename (desktop-artifact-name test-version 'linux 'x64))
  (define artifact (update-artifact 'linux 'x64 (release-asset-url test-version filename)
                                    (make-string 64 #\a) 10 'deb '() #f))
  (define manifest (update-manifest desktop-app-id test-version 1 'stable "2026-11-27T00:00:00Z" "0.1.0" #f #f 100 (list artifact)))
  (define config (updater-config desktop-app-id "0.1.0" 'stable 'linux 'x64 #f #f 0 desktop-max-artifact-size))
  (check-equal? (update-artifact-sha256 (update-candidate-artifact (eligible-candidate config manifest)))
                (make-string 64 #\a))
  ;; The installer URL moves to the edge; the signed size and digest stay.
  (check-equal? (update-artifact-url
                 (update-candidate-artifact (candidate-on-edge (eligible-candidate config manifest))))
                (string-append edge-release-base "/desktop-v0.2.0/" filename))
  (check-equal? (update-artifact-size (update-candidate-artifact (eligible-candidate config manifest))) 10)
  ;; A URL that is not a GitHub release asset is left untouched.
  (define other (update-candidate manifest (struct-copy update-artifact artifact [url "https://other.example/a.deb"])))
  (check-equal? (update-artifact-url (update-candidate-artifact (candidate-on-edge other))) "https://other.example/a.deb")
  (check-false (eligible-candidate (struct-copy updater-config config [current-version test-version]) manifest))
  (check-false (eligible-candidate (struct-copy updater-config config [platform 'windows]) manifest))
  (check-exn exn:fail? (lambda () (eligible-candidate config (struct-copy update-manifest manifest [application-id "other"]))))
  (check-exn exn:fail?
    (lambda () (eligible-candidate config
      (struct-copy update-manifest manifest
        [artifacts (list (struct-copy update-artifact artifact [url "https://other.example/installer.deb"]))])))))
