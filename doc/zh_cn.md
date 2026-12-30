# math-conceal.nvim ☀️

为 [Neovim](https://github.com/neovim/neovim) 提供更快、更精确的 [LaTeX](https://www.latex-project.org/) 和 [Typst](https://github.com/typst/typst) 隐藏功能。公式可以直接在缓冲区里排版成图片，也可以显示为 Unicode 符号；光标移上去就会显示源码。

基于 [pxwg/math-conceal.nvim](https://github.com/pxwg/math-conceal.nvim)。

### Typst 公式

光标移到公式上会显示源码，并在上方给出实时预览。输入时预览同步更新，光标所在的部分标为红色。

![在渲染好的 Typst 公式间移动，并在实时预览下输入新公式](./assets/typst.gif)

### Markdown 公式

文本流式写入缓冲区时（例如大语言模型的输出），公式会随到随渲染。

![带 LaTeX 公式的 Markdown 文本流式写入并即时渲染](./assets/markdown.gif)

### LaTeX 符号

只展开光标下的那个符号，而不是整行。

![在 LaTeX 文件中移动光标，符号逐个展开为源码](./assets/latex.gif)

## 简介

在 neovim `0.11.0` 中，treesitter 查询已更改为允许异步查询，这使我们能够使用 treesitter 查询隐藏 LaTeX 文件。然而，完全使用 `#set! conceal` 指令时仍然很慢，因为在隐藏单个节点时对整个 AST 进行查询的开销很大。

上述问题的基本解决方案来自 [latex.nvim](https://github.com/robbielyman/latex.nvim)，它使用自定义的 `set-pairs` 指令来隐藏 LaTeX 文件。然而，它仍然存在一些性能问题。解决性能问题的方法是考虑使用哈希表来加速模式匹配，而不是在 AST 查询文件中匹配隐藏模式。

## 特性

- 高性能的 LaTeX 和 typst 文件隐藏功能。
- 支持细粒度隐藏模式：
    - 原生 neovim 隐藏模式：展开光标所在行的所有隐藏节点。
    - 细粒度隐藏模式：只展开光标下的隐藏节点。
- 其他 filetype 中的 Typst：通过配置为嵌入 Org、Markdown 代码围栏等 Tree-sitter 宿主中的 Typst 提供渲染与隐藏。
- 支持多种隐藏模式，包括希腊字母、脚本字母、数学符号、字体样式、分隔符和物理单位。
- 多种高亮组用于不同的隐藏模式，允许您自定义每种模式的外观（所有高亮组可以在 [highlights](../highlights/highlights.md) 中找到）。

## 要求

- 所用语言的 Tree-sitter 解析器：`latex`、`typst`、`markdown` 和 `markdown_inline`。
- 将公式渲染成图片还需要：
  - Neovim 0.11 或更新版本。
  - 支持 kitty 图形协议的终端，例如 [kitty](https://sw.kovidgoyal.net/kitty/) 或 [Ghostty](https://ghostty.org/)。
  - 渲染服务。下面的 `build` 会为 macOS（Apple 芯片和 Intel）和 Linux x86_64 下载编译好的程序；其他平台请用 Rust/Cargo 编译。
  - Markdown 首次渲染时需要联网，以下载 [MiTeX](https://github.com/mitex-rs/mitex) 的 Typst 包。

## 安装

### lazy.nvim

```lua
return {
  "ice345/math-conceal.nvim",
  event = "VeryLazy",
  main = "math-conceal",
  version = "*", -- 使用发布版本，保证渲染服务与插件一致
  build = function(plugin) -- 可选：图形化公式渲染需要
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
      enabled = true, -- 启用图形化公式 conceal
    },
  },
}
```

如果想从源码编译渲染服务，或者跟随某个分支，把 `version` 和 `build` 换成：

```lua
build = "cargo build --release --locked --manifest-path service/Cargo.toml",
```

公式没有显示时，运行 `:checkhealth math-conceal` 检查。全部选项见 [`:help math-conceal`](./math-conceal.txt)。

行内公式固定占一行，以便与正文字号一致；分式等较高的公式上下会被裁掉，请改用行间公式。

## 参考

- [ts_query_lsp](https://github.com/ribru17/ts_query_ls) 我使用这个 LSP 作为预提交钩子来格式化查询文件。
- [latex_concealer.nvim](http://github.com/dirichy/latex_concealer.nvim) 提供了一些关于隐藏模式的想法。

## 致谢

- [Freed-Wu](https://github.com/Freed-Wu)：在将本插件发布到 [LuaRocks](https://luarocks.org/modules/pxwg/math-conceal.nvim) 以及重构代码结构以符合 Neovim 插件最佳实践方面起到了关键作用。
- [Dirichy](https://github.com/dirichy)：就 LaTeX 隐藏模式和优化进行了有益的讨论。
- [PartyWumpus](https://github.com/PartyWumpus)：感谢原始 [typst-concealer](https://github.com/PartyWumpus/typst-concealer) 插件，它启发了 Typst 图形化 conceal 支持。
- [latex.nvim](https://github.com/robbielyman/latex.nvim)：为使用自定义隐藏模式（conceal patterns）的想法提供了灵感。
- [latex_concealer.nvim](http://github.com/dirichy/latex_concealer.nvim)：为细粒度隐藏模式的想法提供了灵感。
- [pxwg/typst-concealer](https://github.com/pxwg/typst-concealer)：本插件图形化公式渲染源码所参考的 fork。
