;;; uir-mode.el --- Major mode for tinygrad UIR files -*- lexical-binding: t; -*-

;; Author: Paolo Anzani
;; URL: https://github.com/tinygrad/uir-highlight
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1"))
;; Keywords: languages
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Syntax highlighting for tinygrad and studentgrad UIR (`.uir') files,
;; the Emacs counterpart of the VS Code extension in this repository.
;;
;; Ops, axis types and address spaces use tinygrad's palette, SSA refs and
;; attribute names use the same muted colors as the VS Code decorations.
;; Set `uir-tinygrad-colors' to nil to use theme faces instead.
;;
;; Also provides: `#'/`;' comments, `# EXPECT:' lines, brace-aware
;; indentation, `xref-find-definitions' (M-.) on SSA refs, and imenu.
;;
;; The op and color tables below mirror `gen_grammar.js' and `extension.js';
;; test/emacs.test.js fails when they drift apart.

;;; Code:

(require 'subr-x)
(require 'xref)

(defgroup uir nil
  "Major mode for tinygrad UIR files."
  :group 'languages
  :prefix "uir-")

(defcustom uir-tinygrad-colors t
  "When non-nil, color ops and axis types with tinygrad's palette.
When nil, use `uir-op-face' and `uir-axis-face', so the theme decides.
Revert open UIR buffers after changing this."
  :type 'boolean)

(defcustom uir-indent-offset 2
  "Indentation per nesting level of braces, brackets and parens."
  :type 'integer)

(defface uir-op-face '((t :inherit font-lock-keyword-face))
  "Face for ops without a tinygrad color, or all ops when colors are off.")

(defface uir-axis-face '((t :inherit font-lock-constant-face))
  "Face for axis types and address spaces when tinygrad colors are off.")

(defface uir-ssa-face '((t :foreground "#a0a6b8"))
  "Face for SSA definitions and references such as `%12'.")

(defface uir-key-face '((t :foreground "#888888"))
  "Face for attribute names in `key=value' arguments.")

(defface uir-number-face '((t :inherit font-lock-constant-face))
  "Face for numeric literals, booleans and range ids.")

(defface uir-expect-face '((t :inherit font-lock-doc-face))
  "Face for `# EXPECT:' lines.")

;; Every tinygrad op, plus studentgrad ASSERT (ALL_OPS in gen_grammar.js).
(defconst uir-ops
  '("assert" "special" "buffer" "extern" "alloc" "noop" "rewrite_error" "param" "call" "program"
    "linear" "source" "binary" "sink" "after" "group" "stack" "getaddr" "index" "shrink" "load"
    "store" "wmma" "cast" "bitcast" "exp2" "log2" "sin" "sqrt" "recip" "neg" "trunc"
    "add" "mul" "shl" "shr" "truncdiv" "max" "truncmod" "cmplt" "cmpne" "cmpeq" "xor" "or" "and"
    "threefry" "sub" "fdiv" "pow" "div" "mod" "where" "mulacc"
    "barrier" "range" "if" "end" "endif" "backedge" "const" "custom" "customi" "ins"
    "contiguous_backward" "detach" "stage" "copy" "native" "mselect" "mstack" "custom_function"
    "reshape" "permute" "expand" "pad" "flip" "unshard" "reduce" "allreduce" "pyliteral")
  "All UIR op names, lowercase as rendered.")

;; OP_COLORS in extension.js (tinygrad's uops_colors with readability tweaks).
(defconst uir-op-colors
  '(("load" . "#ffc0c0") ("store" . "#87CEEB") ("const" . "#9e9e9e") ("reduce" . "#FF5B5B")
    ("assert" . "#cccccc") ("range" . "#c8a0e0") ("barrier" . "#ff8080") ("if" . "#c8b0c0")
    ("special" . "#c0c0ff") ("index" . "#D8F9E4") ("stack" . "#D8F9E4")
    ("wmma" . "#efefc0") ("unshard" . "#f6ccff") ("ins" . "#eec4ff")
    ("reshape" . "#D8F9E4") ("expand" . "#D8F9E4") ("permute" . "#D8F9E4") ("pad" . "#D8F9E4")
    ("shrink" . "#D8F9E4") ("flip" . "#D8F9E4")
    ("cast" . "#ffffc0") ("exp2" . "#ffffc0") ("log2" . "#ffffc0") ("sin" . "#ffffc0")
    ("sqrt" . "#ffffc0") ("recip" . "#ffffc0") ("neg" . "#ffffc0") ("trunc" . "#ffffc0")
    ("add" . "#ffffc0") ("mul" . "#ffffc0") ("truncdiv" . "#ffffc0") ("max" . "#ffffc0")
    ("truncmod" . "#ffffc0") ("cmplt" . "#ffffc0") ("cmpne" . "#ffffc0") ("cmpeq" . "#ffffc0")
    ("xor" . "#ffffc0") ("shl" . "#ffffc0") ("shr" . "#ffffc0") ("or" . "#ffffc0")
    ("and" . "#ffffc0") ("sub" . "#ffffc0") ("fdiv" . "#ffffc0") ("pow" . "#ffffc0")
    ("div" . "#ffffc0") ("mod" . "#ffffc0") ("where" . "#ffffc0") ("mulacc" . "#ffffc0")
    ("threefry" . "#ffff80")
    ("buffer" . "#B0BDFF") ("extern" . "#adc3e8") ("getaddr" . "#9DB1F0") ("copy" . "#ff90c0")
    ("native" . "#bf71b6") ("custom_function" . "#bf71b6")
    ("call" . "#00B7C8") ("param" . "#14686F") ("source" . "#c0c0c0") ("binary" . "#404040")
    ("linear" . "#7DF4FF") ("alloc" . "#C07788")
    ("allreduce" . "#ff40a0") ("mselect" . "#d040a0") ("mstack" . "#d040a0")
    ("stage" . "#FFC14D") ("rewrite_error" . "#1a1b26") ("after" . "#8A7866")
    ("end" . "#746c64") ("backedge" . "#464752"))
  "Foreground color of each colored op.")

;; AXIS_COLORS in extension.js (tinygrad's axis_colors, ANSI names as hex).
(defconst uir-axis-colors
  '(("DEVICE" . "#16C60C") ("GLOBAL" . "#3B78FF") ("LOCAL" . "#61D6D6") ("WARP" . "#61D6D6")
    ("WEAK" . "#E74856") ("LOOP" . "#E74856") ("UPCAST" . "#F9F1A5"))
  "Foreground color of each axis type.")

;; ADDRSPACE_COLORS in extension.js (studentgrad address spaces).
(defconst uir-addrspace-colors
  '(("GLOBAL" . "#3B78FF") ("ALU" . "#ffffc0"))
  "Foreground color of each address space.")

(defun uir--color-face (colors fallback)
  "Face for the current match: its color in COLORS, else FALLBACK."
  (let ((color (and uir-tinygrad-colors (cdr (assoc (match-string 0) colors)))))
    (if color (list :foreground color) fallback)))

(defconst uir--ssa-re "%[[:alnum:]_]+")

(defvar uir-font-lock-keywords
  `(("^#[ \t]*EXPECT\\b.*$" 0 'uir-expect-face t)
    (,uir--ssa-re . 'uir-ssa-face)
    ;; Before ops, so `op=add' colors `op' as a key and an op name used as a key stays gray.
    ("\\_<\\([[:alpha:]_][[:alnum:]_]*\\)=" 1 'uir-key-face)
    (,(regexp-opt uir-ops 'symbols) 0 (uir--color-face uir-op-colors 'uir-op-face))
    (,(regexp-opt (mapcar #'car uir-addrspace-colors) 'symbols)
     0 (uir--color-face uir-addrspace-colors 'uir-axis-face))
    (,(regexp-opt (mapcar #'car uir-axis-colors) 'symbols)
     0 (uir--color-face uir-axis-colors 'uir-axis-face))
    (,(regexp-opt '("void" "int" "float" "weakint" "weakfloat" "bool" "bf16" "f16" "f32" "f64"
                    "i8" "i16" "i32" "i64" "u8" "u16" "u32" "u64")
                  'symbols)
     . font-lock-type-face)
    (,(regexp-opt '("True" "False" "true" "false" "inf" "nan") 'symbols) . 'uir-number-face)
    ("\\_<r[0-9]+\\(?:_[0-9]+\\)*\\_>" . 'uir-number-face)
    ("-?\\_<0x[0-9a-fA-F.]+p[+-]?[0-9]+\\_>" . 'uir-number-face)
    ("-?\\_<0x[0-9a-fA-F]+\\_>" . 'uir-number-face)
    ("-?\\_<[0-9]+\\(?:\\.[0-9]+\\)?\\(?:e[+-]?[0-9]+\\)?\\_>" . 'uir-number-face))
  "Font-lock rules for `uir-mode'.  Earlier rules win.")

(defvar uir-mode-syntax-table
  (let ((st (make-syntax-table)))
    (modify-syntax-entry ?# "<" st)
    (modify-syntax-entry ?\; "<" st)
    (modify-syntax-entry ?\n ">" st)
    (modify-syntax-entry ?\" "\"" st)
    (modify-syntax-entry ?' "\"" st)
    (modify-syntax-entry ?\\ "\\" st)
    ;; `%12' and `custom_function' are single symbols.
    (modify-syntax-entry ?% "_" st)
    (modify-syntax-entry ?_ "_" st)
    (dolist (c '(?= ?: ?, ?- ?+ ?. ?*))
      (modify-syntax-entry c "." st))
    st)
  "Syntax table for `uir-mode'.")

(defun uir-indent-line ()
  "Indent the current line by its brace, bracket and paren depth."
  (interactive)
  (let* ((depth (car (save-excursion (syntax-ppss (line-beginning-position)))))
         (closer (save-excursion (back-to-indentation) (looking-at-p "[]})]")))
         (offset (- (current-column) (current-indentation))))
    (indent-line-to (* uir-indent-offset (max 0 (if closer (1- depth) depth))))
    (when (> offset 0) (forward-char offset))))

;;; xref: jump from an SSA ref to its `%name = ...' definitions.

(defun uir--xref-backend () 'uir)

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql uir)))
  (let ((symbol (thing-at-point 'symbol t)))
    (and symbol (string-prefix-p "%" symbol) symbol)))

(cl-defmethod xref-backend-definitions ((_backend (eql uir)) identifier)
  ;; Every assignment outside comments and strings; shadowed names give several.
  (let ((re (concat "\\_<" (regexp-quote identifier) "\\_>[ \t]*="))
        defs)
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (while (re-search-forward re nil t)
          (let ((start (match-beginning 0)))
            (unless (save-excursion (nth 8 (syntax-ppss start)))
              (push (xref-make (string-trim (buffer-substring (line-beginning-position)
                                                              (line-end-position)))
                               (xref-make-buffer-location (current-buffer) start))
                    defs))))))
    (nreverse defs)))

(cl-defmethod xref-backend-identifier-completion-table ((_backend (eql uir)))
  (let (names)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward uir--ssa-re nil t)
        (push (match-string-no-properties 0) names)))
    (delete-dups names)))

;;;###autoload
(define-derived-mode uir-mode prog-mode "UIR"
  "Major mode for tinygrad and studentgrad UIR files."
  (setq-local font-lock-defaults '(uir-font-lock-keywords))
  (setq-local comment-start "# ")
  (setq-local comment-start-skip "[#;]+[ \t]*")
  (setq-local indent-line-function #'uir-indent-line)
  (setq-local electric-indent-chars (append "}])" electric-indent-chars))
  (setq-local imenu-generic-expression `((nil ,(concat "^[ \t]*\\(" uir--ssa-re "\\)[ \t]*=") 1)))
  (add-hook 'xref-backend-functions #'uir--xref-backend nil t))

(with-eval-after-load 'hideshow
  (add-to-list 'hs-special-modes-alist '(uir-mode "{" "}" "[#;]")))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.uir\\'" . uir-mode))

(provide 'uir-mode)
;;; uir-mode.el ends here
