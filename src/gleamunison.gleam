import argv
import dogfood
import gleam/dict
import gleam/int
import gleam/io
import gleam/list
import gleam/result
import gleamunison/cli_datalog
import gleamunison/cli_evidence
import gleamunison/cli_find
import gleamunison/cli_fmt
import gleamunison/cli_llm
import gleamunison/cli_log
import gleamunison/cli_lsp
import gleamunison/cli_mcp
import gleamunison/cli_pkg
import gleamunison/cli_publish
import gleamunison/cli_purge
import gleamunison/cli_replay
import gleamunison/cli_result
import gleamunison/cli_run
import gleamunison/cli_sync
import gleamunison/cli_tape_to_test
import gleamunison/cli_test
import gleamunison/cli_unpublish
import gleamunison/cli_watch
import gleamunison/http
import gleamunison/repl
import gleamunison/verify
import gleamunison/version

const server_usage = "usage: gleam run -- server [port]"

pub fn main() -> Nil {
  run(argv.load().arguments)
}

@external(erlang, "gleamunison_render", "setup_stdio")
fn setup_stdio() -> Nil

@external(erlang, "gleamunison_definition_codec", "version")
fn definition_codec_version() -> Int

pub fn run(args: List(String)) -> Nil {
  // Before any command writes: the console device defaults to latin1, which
  // escapes every codepoint outside Latin-1 as \x{...} — including the em dash
  // in this program's own help text. One call at the entry point, so no command
  // has to remember.
  setup_stdio()
  case args {
    [] -> print_help()
    ["llm", ..rest] -> cli_result.print(cli_llm.command_result(rest))
    ["datalog", path] ->
      cli_datalog.run(path)
      |> result.map_error(fn(err) { "ERROR: " <> err })
      |> cli_result.print
    ["datalog"] -> cli_result.fail("usage: gleam run -- datalog <file.lisp>")
    ["mcp", ..rest] -> cli_result.finish(cli_mcp.command(rest))
    ["find", ..rest] -> cli_result.finish(cli_find.command(rest))
    ["fmt", ..rest] -> cli_result.finish(cli_fmt.run(rest))
    ["run", ..rest] -> cli_run.command(rest)
    ["replay", ..rest] -> cli_result.finish(cli_replay.command(rest))
    ["tape-to-test", ..rest] -> cli_tape_to_test.command(rest)
    ["test", ..rest] -> cli_test.command(rest)
    ["publish", ..rest] -> cli_publish.command(rest)
    ["unpublish", ..rest] -> cli_unpublish.command(rest)
    ["purge", ..rest] -> cli_purge.command(rest)
    ["evidence", ..rest] -> cli_result.finish(cli_evidence.command(rest))
    ["lsp", ..rest] -> cli_lsp.command(rest)
    ["log", ..rest] -> cli_log.command(rest)
    ["sync", ..rest] -> cli_result.finish_coded(cli_sync.command(rest))
    ["pkg", ..rest] -> cli_result.finish_coded(cli_pkg.command(rest))
    ["watch", path] -> cli_watch.command(path)
    ["watch"] -> cli_result.fail("usage: gleam run -- watch <file.lisp>")
    ["repl", ..paths] -> repl.start_repl_loading(paths)
    ["version"] -> io.println(version.current())
    // Storage/schema compatibility gate: upgrade tooling compares this
    // across releases; a bump means stores need an explicit migration.
    ["schema-version"] -> io.println(int.to_string(definition_codec_version()))
    ["--help"] -> print_help()
    ["help"] -> print_help()
    ["demo", ..] -> print_help()
    ["server", ..rest] ->
      case server_port(rest) {
        Ok(port) ->
          http.start_server(port)
          |> result.map_error(fn(err) { "ERROR: " <> err })
          |> cli_result.finish
        Error(usage) -> cli_result.fail(usage)
      }
    ["verify", path] ->
      verify.verify_file(path)
      |> result.map(fn(msg) { "OK: " <> msg })
      |> result.map_error(fn(err) { "ERROR: " <> err })
      |> cli_result.print
    // A usage refusal like its datalog and watch siblings. Bare `verify` used
    // to be handed the path "8080": the server's default port doubled as the
    // missing-argument sentinel for every fallthrough command.
    ["verify", ..] -> cli_result.fail("usage: gleam run -- verify <file.lisp>")
    ["all", ..] -> run_all_levels()
    [cmd, ..] -> dispatch_level(cmd)
  }
}

/// The server's port, decided as data before anything starts: the default
/// when omitted, the integer when given, a usage refusal for junk or for a
/// second argument (`server 9000 extra` used to bind 8080, dropping the port
/// that was typed). Pub for one reason, recorded like the seams in dbc0937:
/// `run` halts the VM on every refusal, so test/cli_entry_test.gleam is the
/// only place these answers can be pinned.
pub fn server_port(rest: List(String)) -> Result(Int, String) {
  case rest {
    [] -> Ok(8080)
    [port] -> int.parse(port) |> result.replace_error(server_usage)
    [_, ..] -> Error(server_usage)
  }
}

/// The level table is only built when a level command needs it. `--help`,
/// `version`, `datalog` and every other command used to pay for 6,696 tuples
/// and a full dict construction before dispatch even looked at argv.
fn levels() -> Result(dict.Dict(String, fn() -> Nil), String) {
  dogfood.all_levels()
}

fn dispatch_level(cmd: String) -> Nil {
  case levels() {
    Ok(table) ->
      case dict.get(table, cmd) {
        Ok(f) -> f()
        Error(_) -> {
          io.println(
            "Unknown command: '" <> cmd <> "'. Run --help for the list.",
          )
          cli_result.halt_failure()
        }
      }
    Error(e) -> level_data_error(e)
  }
}

fn run_all_levels() -> Nil {
  case levels() {
    Ok(table) -> {
      let keys = dict.keys(table)
      list.each(keys, fn(key) {
        case dict.get(table, key) {
          Ok(f) -> f()
          Error(_) -> Nil
        }
      })
      io.println(
        "=== " <> int.to_string(list.length(keys)) <> " levels complete ===",
      )
    }
    Error(e) -> level_data_error(e)
  }
}

fn level_data_error(message: String) -> Nil {
  // Both lines are the diagnostic, so both go to stderr: stdout carries only
  // a result, which is cli_result's contract for every command.
  io.println_error("ERROR: " <> message)
  io.println_error(
    "This build cannot run levels: the level data file is missing.",
  )
  cli_result.halt_failure()
}

fn print_help() -> Nil {
  io.println("Gleamunison — content-addressed language runtime on the BEAM")
  io.println("Usage: gleamunison <command> [args]")
  io.println("")
  io.println("Runtime")
  io.println("  server [port]          start the web server (default 8080)")
  io.println(
    "  repl [file.lisp ...]   interactive REPL, optionally preloading files",
  )
  io.println("  verify <file>          verify a scratch.lisp file")
  io.println("  run <content-hash>     run a definition from the store by hash")
  io.println("  datalog <file.lisp>    run a datalog program")
  io.println("  fmt <file>             rewrite a file in place")
  io.println("  all                    run every implemented level")
  io.println("  levelN                 run level N")
  io.println("  version                print the runtime version")
  io.println("  schema-version         print the storage/codec schema version")
  io.println("")
  io.println("Definitions and evidence")
  io.println(
    "  publish <file.lisp>    publish a definition behind the evidence gate",
  )
  io.println(
    "  unpublish <name>       retract a name: index line, binding, and bytes",
  )
  io.println(
    "  purge <hash> [--yes]   remove a definition and its exclusive deps",
  )
  io.println("  log [content|exec]     what the store has seen (--tail N)")
  io.println("  evidence <hash>        list attestations for a content hash")
  io.println(
    "  evidence attest <hash> io <note...>   record a human attestation",
  )
  io.println("  test <file.lisp>       run the test forms in a file")
  io.println("  replay <file.lisp> <def> <tape.json>  replay a recorded tape")
  io.println(
    "  tape-to-test <file.lisp> <def> <tape.json>  turn a tape into a test",
  )
  io.println("")
  io.println("Discovery and agents")
  io.println(
    "  find <intent> [--load f] [--limit N]  search definitions by intent",
  )
  io.println("  llm [openai|anthropic] <prompt>       call an LLM")
  io.println("  mcp [port] [--load f]  MCP server for agents (default 8099)")
  io.println("  lsp                    language server on stdio")
  io.println("")
  io.println("Distribution")
  io.println(
    "  sync <host:port> [--store path] [--branch name]  sync with a peer",
  )
  io.println("  pkg install <manifest-hash> [--peer host:port]")
  io.println("  pkg publish <file.lisp> --name <pkg> --version <v>")
  io.println(cli_watch.usage())
  io.println("  help, --help, demo     this list")
}
