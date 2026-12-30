# math-conceal.nvim ☀️

中文版文档：[zh-cn](./doc/zh_cn.md)

Faster and more precise [LaTeX](https://www.latex-project.org/) and [Typst](https://github.com/typst/typst) conceal for [Neovim](https://github.com/neovim/neovim). Formulas are typeset as images right in the buffer, or shown as Unicode symbols; put the cursor on one and its source comes back.

Based on [pxwg/math-conceal.nvim](https://github.com/pxwg/math-conceal.nvim).

### Typst equations

Move onto a formula to see its source with a live preview above it. The preview follows while you type and marks the part under the cursor in red.

![Moving through rendered Typst equations and typing a new one with live preview](./doc/assets/typst.gif)

### Markdown equations

Rendering keeps up with text that is streamed into the buffer, such as the output of a language model.

![Markdown text with LaTeX equations streaming into a buffer and rendering as it arrives](./doc/assets/markdown.gif)

### LaTeX symbols

Only the symbol under the cursor is expanded, not the whole line.

![Moving through a LaTeX file while single symbols expand to their source](./doc/assets/latex.gif)

## Features

- High performance conceal for LaTeX and typst files.
- Fine grained conceal patterns:
  - Original neovim conceal patterns: expand *all* concealed nodes on the line where the cursor is located.
  - Fine grained conceal patterns: only expand the concealed node under the cursor.
- Image overlay conceal: Using [kitty graphic protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/) to show the compiled equations instead of source code.
- Typst in other filetypes: render and conceal Typst embedded in Org, Markdown fences, and other Tree-sitter hosts from configuration.
- Support multiple conceal patterns, including greek letters, script letters, math symbols, font styles, delimiters, and physical units.
- Multiple highlight groups for different conceal patterns, allowing you to customize the appearance of each pattern (all highlight groups can be found in [highlights](./highlights/highlights.md)).

## Requirements

- Tree-sitter parsers for the languages you use: `latex`, `typst`, `markdown`, and `markdown_inline`.
- For equations rendered as images:
  - Neovim 0.11 or newer.
  - A terminal with the kitty graphics protocol, such as [kitty](https://sw.kovidgoyal.net/kitty/) or [Ghostty](https://ghostty.org/).
  - The rendering service. The `build` hook below downloads it for macOS (Apple silicon and Intel) and Linux x86_64. On other platforms, build it with Rust/Cargo.
  - For Markdown, network access the first time, to download the [MiTeX](https://github.com/mitex-rs/mitex) Typst package.

## Installation

### lazy.nvim

```lua
return {
  "ice345/math-conceal.nvim",
  event = "VeryLazy",
  main = "math-conceal",
  version = "*", -- use a release tag so the service matches the plugin
  build = function(plugin) -- optional: graphical equation conceal
    require("math-conceal.install").install({ root = plugin.dir, wait = true })
  end,
  --- @type LaTeXConcealOptions
  opts = {
    conceal = {
      "greek",
      "script",
      "math",
      "font",
      "delim",
      "phy",
    },
    ft = { "plaintex", "tex", "context", "bibtex", "markdown", "typst" },
    opt = {
      conceallevel = 2,
      concealcursor = "n",
    },
    image = {
      enabled = true, -- set true to enable graphical equation conceal
    },
  },
}
```

To build the service from source instead, or to follow a branch, use this in place of `version` and `build`:

```lua
build = "cargo build --release --locked --manifest-path service/Cargo.toml",
```

Run `:checkhealth math-conceal` if formulas do not show up. All options are described in [`:help math-conceal`](./doc/math-conceal.txt).

Inline formulas are kept to one row so that they match the text size. Tall ones, such as fractions, are cut off at the top and bottom; write those as display equations.

## References

- [ts_query_lsp](https://github.com/ribru17/ts_query_ls) I use this LSP as a pre-commit hook to format the query file.
- [latex_concealer.nvim](http://github.com/dirichy/latex_concealer.nvim) for some ideas about conceal patterns.

## Acknowledgements

- [Freed-Wu](https://github.com/Freed-Wu): Instrumental in publishing this plugin to [LuaRocks](https://luarocks.org/modules/pxwg/math-conceal.nvim) and refactoring the code structure to fit the best practices for Neovim plugins.
- [Dirichy](https://github.com/dirichy): for helpful discussions about LaTeX conceal patterns and optimizations.
- [PartyWumpus](https://github.com/PartyWumpus): for the original [typst-concealer](https://github.com/PartyWumpus/typst-concealer) plugin, which inspired Typst graphical conceal support.
- [latex.nvim](https://github.com/robbielyman/latex.nvim) for the idea of using customized conceal patterns.
- [latex_concealer.nvim](http://github.com/dirichy/latex_concealer.nvim) for the idea of fine grained conceal patterns.
- [pxwg/typst-concealer](https://github.com/pxwg/typst-concealer) as the fork whose renderer source was adapted into this plugin.
