import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{Some}
import gleam/string
import gleamunison/dynamic_ffi.{to_dynamic}
import gleamunison/generation_request
import gleamunison/schema_printer
import gleeunit/should

pub fn request_rejects_storage_controls_and_unknown_signatures_test() {
  let branch_args =
    dict.from_list([
      #("template", to_dynamic("generate")),
      #("signature", to_dynamic("int")),
      #("branch", to_dynamic("other")),
    ])
  let assert Error(branch_error) = generation_request.plan(branch_args)
  string.contains(branch_error, "unknown argument") |> should.be_true

  let signature_args =
    dict.from_list([
      #("template", to_dynamic("generate")),
      #("signature", to_dynamic("anything the model likes")),
    ])
  let assert Error(signature_error) = generation_request.plan(signature_args)
  string.contains(signature_error, "signature must use") |> should.be_true
}

pub fn request_decodes_explicit_generation_target_test() {
  let args =
    dict.from_list([
      #("template", to_dynamic("generate a target and its helpers")),
      #("signature", to_dynamic("int")),
      #("target", to_dynamic("generated-number")),
    ])
  let assert Ok(plan) = generation_request.plan(args)
  plan.max_attempts |> should.equal(3)
  plan.target |> should.equal(Some("generated-number"))
  string.contains(plan.template, "target term named generated-number")
  |> should.be_true
}

pub fn request_rejects_empty_generation_target_test() {
  let args =
    dict.from_list([
      #("template", to_dynamic("generate")),
      #("signature", to_dynamic("int")),
      #("target", to_dynamic("  ")),
    ])
  let assert Error(message) = generation_request.plan(args)
  string.contains(message, "empty argument: target") |> should.be_true
}

pub fn request_decodes_function_signature_and_budget_test() {
  let args =
    dict.from_list([
      #("template", to_dynamic("make a greeter with {{signature}}")),
      #("signature", to_dynamic("(string, int) -> string")),
      #("max_attempts", to_dynamic(4)),
    ])
  let assert Ok(plan) = generation_request.plan(args)
  plan.max_attempts |> should.equal(4)
  plan.variables |> should.equal([])
  string.contains(plan.template, "exactly source and signature")
  |> should.be_true
}

pub fn request_decodes_durable_read_signature_test() {
  let args =
    dict.from_list([
      #("template", to_dynamic("read durable facts")),
      #("signature", to_dynamic("list")),
    ])
  let assert Ok(plan) = generation_request.plan(args)
  schema_printer.to_schema(plan.signature) |> should.equal("list")
}

pub fn request_rejects_non_string_variables_test() {
  let variables = dict.from_list([#("count", to_dynamic(3))])
  let args =
    dict.from_list([
      #("template", to_dynamic("generate")),
      #("signature", to_dynamic("int")),
      #("variables", to_dynamic(variables)),
    ])
  let assert Error(message) = generation_request.plan(args)
  string.contains(message, "variables must be a string map") |> should.be_true
}

/// The refusal names the bound its own const owns. Raise
/// `max_signature_params` without touching the sentence and this fails.
pub fn signature_ceiling_refusal_names_the_owned_bound_test() {
  let params =
    list.repeat("int", generation_request.max_signature_params + 1)
    |> string.join(", ")
  let args =
    dict.from_list([
      #("template", to_dynamic("generate")),
      #("signature", to_dynamic("(" <> params <> ") -> int")),
    ])
  let assert Error(message) = generation_request.plan(args)
  message
  |> should.equal(
    "agent_generate: function signature exceeds "
    <> int.to_string(generation_request.max_signature_params)
    <> " parameters",
  )
}
