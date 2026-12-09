//// The CLI failure boundary has two codes on purpose: 1 refused (the command
//// understood the request and declined it), 2 unresolvable (the request named
//// something absent). A script reads the code, so a mislabel is a wrong
//// answer. These pins drive the command entrypoints that answer without
//// touching a store, so the mapping is pinned at the site that decides it.

import gleamunison/cli_evidence
import gleamunison/cli_find
import gleamunison/cli_fmt
import gleamunison/cli_lifecycle
import gleamunison/cli_mcp
import gleamunison/cli_result
import gleeunit/should

pub fn find_flag_errors_are_refusals_not_absent_stores_test() {
  // Every one of these used to exit 2, telling a script the store was absent
  // when the command had in fact understood the request and declined it.
  cli_find.command(["--limit", "0"])
  |> should.equal(Error(#(cli_result.refused, "--limit must be positive")))

  cli_find.command(["--limit", "abc"])
  |> should.equal(Error(#(cli_result.refused, "--limit needs a number")))

  cli_find.command(["--limit"])
  |> should.equal(Error(#(cli_result.refused, "--limit needs a number")))

  cli_find.command(["--load"])
  |> should.equal(Error(#(cli_result.refused, cli_lifecycle.load_needs_a_path)))
}

pub fn find_usage_is_a_refusal_test() {
  cli_find.command([])
  |> should.equal(
    Error(#(
      cli_result.refused,
      "usage: gleam run -- find <intent> [--load file.lisp ...] [--limit N]",
    )),
  )
}

pub fn fmt_separates_refusal_from_absent_file_test() {
  cli_fmt.run([])
  |> should.equal(
    Error(#(
      cli_result.refused,
      "usage: gleam run -- fmt <file>  (rewrites in place)",
    )),
  )

  // The file is named and absent: that is the unresolvable tier.
  cli_fmt.run(["/nonexistent/gleamunison-fmt-subject.lisp"])
  |> should.equal(
    Error(#(
      cli_result.unresolvable,
      "fmt: cannot read /nonexistent/gleamunison-fmt-subject.lisp",
    )),
  )
}

pub fn mcp_unknown_argument_is_a_refusal_test() {
  cli_mcp.command(["--bogus"])
  |> should.equal(
    Error(#(cli_result.refused, cli_lifecycle.unknown_argument("--bogus"))),
  )
}

pub fn evidence_non_hash_subject_is_a_refusal_test() {
  cli_evidence.command(["zzz"])
  |> should.equal(
    Error(#(
      cli_result.refused,
      "evidence: 'zzz' is not a content hash (expected 64 hex digits)",
    )),
  )
}
