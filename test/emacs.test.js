const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const { execFileSync, spawnSync } = require("node:child_process");
const { test } = require("node:test");

const MODE = path.join(__dirname, "../uir-mode.el");
const elisp = fs.readFileSync(MODE, "utf8");

// Evaluate a `const NAME = ...;` literal from a JS source without running the file.
function jsConst(file, ...names) {
  const source = fs.readFileSync(path.join(__dirname, "..", file), "utf8");
  const context = {};
  for (const name of names) {
    const match = source.match(new RegExp(`const ${name} = ([\\[{][\\s\\S]*?[\\]}]);`));
    assert.ok(match, `${name} not found in ${file}`);
    vm.runInNewContext(`${name} = ${match[1]}`, context);
  }
  return context;
}

function elispList(name) {
  const match = elisp.match(new RegExp(`\\(defconst ${name}\\s+'\\(([\\s\\S]*?)\\)\\s+"`));
  assert.ok(match, `${name} not found in uir-mode.el`);
  return match[1];
}

function elispColors(name) {
  return Object.fromEntries([...elispList(name).matchAll(/\("(\w+)" \. "(#[0-9a-fA-F]{6})"\)/g)].map(m => [m[1], m[2]]));
}

test("emacs op list and palette stay in sync with the VS Code extension", () => {
  const { ALL_OPS } = jsConst("gen_grammar.js", "ALL_OPS");
  const { OP_COLORS, AXIS_COLORS, ADDRSPACE_COLORS } = jsConst("extension.js", "OP_COLORS", "AXIS_COLORS", "ADDRSPACE_COLORS");
  assert.deepEqual([...elispList("uir-ops").matchAll(/"(\w+)"/g)].map(m => m[1]), [...ALL_OPS]);
  assert.deepEqual(elispColors("uir-op-colors"), { ...OP_COLORS });
  assert.deepEqual(elispColors("uir-axis-colors"), { ...AXIS_COLORS });
  assert.deepEqual(elispColors("uir-addrspace-colors"), { ...ADDRSPACE_COLORS });
});

const hasEmacs = spawnSync("emacs", ["--version"]).status === 0;
const skip = !hasEmacs && "emacs not installed";

// Run EXPR in a uir-mode buffer holding TEXT and return its JSON-encoded value.
function emacs(text, expr) {
  const program = `(progn (require 'json)
    (with-temp-buffer (insert (getenv "UIR_TEXT")) (uir-mode) (font-lock-ensure)
      (princ (json-encode ${expr}))))`;
  const out = execFileSync("emacs", ["-Q", "--batch", "-l", MODE, "--eval", program], {
    env: { ...process.env, UIR_TEXT: text }, encoding: "utf8", timeout: 10000,
  });
  return JSON.parse(out);
}

// Map each token in TOKENS (searched left to right) to its face: a color for
// anonymous `(:foreground ...)` faces, else the face name.
function faces(text, tokens) {
  const runs = emacs(text, `(let (runs (pos (point-min)))
    (while (< pos (point-max))
      (let ((next (next-single-property-change pos 'face nil (point-max)))
            (face (get-text-property pos 'face)))
        (when face
          (push (vector (1- pos) (1- next)
                        (cond ((plist-get face :foreground))
                              ((symbolp face) (symbol-name face))
                              (t (symbol-name (car face))))) runs))
        (setq pos next)))
    (vconcat (nreverse runs)))`);
  let cursor = 0;
  return tokens.map(token => {
    const start = text.indexOf(token, cursor);
    assert.ok(start >= 0, `Missing token: ${token}`);
    cursor = start + token.length;
    const run = runs.find(([s, e]) => s <= start && start < e);
    return [token, run ? run[2] : null];
  });
}

test("ops, refs, keys, axis types and address spaces use the tinygrad palette", { skip }, () => {
  const text = "%4 = store (index %alloced, %loop), %loop\n%loop = range 3 : LOOP 0\n" +
    "%x = param [] [0 9] slot=0 dtype=i32 addrspace=ALU\n%r = reduce %x : op=add pop=1 GLOBAL\n";
  assert.deepEqual(faces(text, ["%4", "store", "index", "%alloced", "range", "LOOP", "slot", "i32", "ALU", "reduce", "op", "add", "GLOBAL"]), [
    ["%4", "uir-ssa-face"], ["store", "#87CEEB"], ["index", "#D8F9E4"], ["%alloced", "uir-ssa-face"],
    ["range", "#c8a0e0"], ["LOOP", "#E74856"], ["slot", "uir-key-face"], ["i32", "font-lock-type-face"],
    ["ALU", "#ffffc0"], ["reduce", "#FF5B5B"], ["op", "uir-key-face"], ["add", "#ffffc0"], ["GLOBAL", "#3B78FF"],
  ]);
});

test("op names respect token boundaries and fall back to uir-op-face", { skip }, () => {
  const text = "%a = custom_function custom sink add_suffix %add add=1\n";
  assert.deepEqual(faces(text, ["custom_function", "custom", "sink", "add_suffix", "%add", "add="]), [
    ["custom_function", "#bf71b6"], ["custom", "uir-op-face"], ["sink", "uir-op-face"],
    ["add_suffix", null], ["%add", "uir-ssa-face"], ["add=", "uir-key-face"],
  ]);
});

test("comments, EXPECT lines and strings hide ops", { skip }, () => {
  const text = "# load %x\n; store\n# EXPECT: 3\n%s = custom \"load\" 'store'\n";
  assert.deepEqual(faces(text, ["load", "store", "EXPECT", "load", "store"]), [
    ["load", "font-lock-comment-face"], ["store", "font-lock-comment-face"], ["EXPECT", "uir-expect-face"],
    ["load", "font-lock-string-face"], ["store", "font-lock-string-face"],
  ]);
});

test("numeric literals, booleans and range ids", { skip }, () => {
  const text = "%n = const -4 0x1f 0x1.8p3 1.5e-3 inf True r1_2\n";
  const tokens = ["-4", "0x1f", "0x1.8p3", "1.5e-3", "inf", "True", "r1_2"];
  assert.deepEqual(faces(text, tokens), tokens.map(t => [t, "uir-number-face"]));
});

test("indentation follows nested scopes", { skip }, () => {
  const fixture = fs.readFileSync(path.join(__dirname, "fixtures/studentgrad.uir"), "utf8");
  const flat = fixture.replace(/^[ \t]+/gm, "");
  assert.notEqual(flat, fixture);
  assert.equal(emacs(flat, "(progn (indent-region (point-min) (point-max)) (buffer-string))"), fixture);
});

test("xref finds every definition of a shadowed SSA name", { skip }, () => {
  const fixture = fs.readFileSync(path.join(__dirname, "fixtures/studentgrad.uir"), "utf8");
  const lines = emacs(fixture, `(vconcat (mapcar (lambda (item)
    (line-number-at-pos (xref-location-marker (xref-item-location item))))
    (xref-backend-definitions 'uir "%value")))`);
  const expectedLines = fixture.split("\n").flatMap((line, i) => /^\s*%value =/.test(line) ? [i + 1] : []);
  assert.equal(expectedLines.length, 3);
  assert.deepEqual(lines, expectedLines);
});
