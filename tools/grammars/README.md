# canopy_grammars

This companion Nimble package builds only the languages an application imports.
Install tree-sitter CLI 0.27.0 and Python 3.9 or newer. From the Canopy root run

    python3 tools/grammars/prepare.py
    nim c -r --path:tools/grammars/src --out:build/grammar-check tools/grammars/check.nim

Preparation checks out the revisions in lock.json and copies C sources, queries
and licenses under the ignored vendor directory. Generated grammars use ABI 15.
Pass an existing clean checkout cache as the first argument to work offline.
Keep the vendor tree when installing the package locally. The Nim bindings use
Canopy's license. The grammars retain their own licenses, including MPL-2.0 for
Nim. Refer to the locked repositories for the corresponding sources. No binary
distribution or separate registry publication is part of this checkout.

Import canopy/ext/treesitter/treesitter and canopy_grammars/json, then pass
treeHighlighter([jsonGrammar()]) to initCode. A Markdown grammar can dispatch
fenced content to any registered language. The smoke check covers all parsers,
a streaming JSON edit and an injected JSON number in a Markdown document.
