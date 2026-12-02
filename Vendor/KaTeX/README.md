# KaTeX (vendored)

KaTeX 0.19.1 (MIT, see LICENSE), from the `katex.tar.gz` asset of https://github.com/KaTeX/KaTeX/releases/tag/v0.19.1.

Kept: `katex.min.js`, `katex.min.css` and `fonts/*.woff2` (WebKit loads the woff2 files first, so
the `.woff` and `.ttf` fallbacks the stylesheet also lists are left out). `math.html` is ours: the
page `KaTeXRenderer` in `Sources/Pre/ChatMathRenderer.swift` loads to typeset chat display
equations. `scripts/build-app.sh` copies this folder to `Contents/Resources/KaTeX`.

To update, download a newer release's `katex.tar.gz` and replace the same files.
