# Gleamunison LSP Server

## Architecture

The Gleamunison Language Server Protocol backend provides IDE integration
over stdio using JSON-RPC 2.0. `lsp.gleam` owns the protocol and the
document store. `lsp_features.gleam` owns hover, go-to-definition, and
completion. The feature handlers are pure: a message and the document
store go in, reply strings come out. There is no ETS cache and no
background elaborator.

## Capabilities

`initialize` advertises all four. The dispatcher in `lsp.gleam` answers
each one.

| Capability | Status | What it does |
|---|---|---|
| `textDocument/didOpen`, `textDocument/didChange` | Shipped | Store the buffer and publish diagnostics |
| `textDocument/completion` | Shipped | Identifiers in scope at the cursor |
| `textDocument/hover` | Shipped | The type at the cursor |
| `textDocument/definition` | Shipped | The binding the name resolves to |

Diagnostics are published as `textDocument/publishDiagnostics`. They are
not a separate request method.

## Editor setup

```sh
# Helix
[language-server.gleamunison]
command = "gleamunison"
args = ["lsp"]

# Vim/Neovim
let g:lsp_settings = {
  \ 'gleamunison': {'cmd': ['gleamunison', 'lsp']},
  \ }
```

No VS Code extension is published. `code --install-extension
gleamunison-lsp` installs nothing.

## Wire shape

```json
{"jsonrpc":"2.0","method":"textDocument/completion","params":{"textDocument":{"uri":"file:///test.lisp"},"position":{"line":10,"character":5}}}
```

The buffer is Unison surface syntax, an `.lisp` file, not `.gleam`.
