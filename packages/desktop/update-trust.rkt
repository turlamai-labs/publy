#lang racket/base
;; Compatibility shim: the trust root lives in update.rkt (the family kit
;; identifier module). Everything requiring update-trust.rkt keeps working.
(require "update.rkt")
(provide (all-from-out "update.rkt"))
