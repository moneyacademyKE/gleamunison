//// A CLI owns its store handle: errors are data, and every completed
//// action closes before its result reaches the process-exit boundary.

import gleam/result
import gleamunison/storage
import simplifile

/// Open a store, run the action, close the store. Errors carry a String.
pub fn with_dets(
  path: String,
  run: fn(storage.StorageAdapter) -> Result(a, String),
) -> Result(a, String) {
  with_dets_mapped(path, run, fn(message) { message })
}

/// Same lifecycle for a caller whose error type is richer than String — a CLI
/// whose exit code is part of the contract, for instance. `on_store_error`
/// lifts the store's own failures into that type so one channel carries every
/// failure.
pub fn with_dets_mapped(
  path: String,
  run: fn(storage.StorageAdapter) -> Result(a, e),
  on_store_error: fn(String) -> e,
) -> Result(a, e) {
  use _ <- result.try(
    simplifile.create_directory_all(storage.directory_of(path))
    |> result.map_error(fn(e) {
      on_store_error(
        "cannot create store directory: " <> simplifile.describe_error(e),
      )
    }),
  )
  use adapter <- result.try(
    storage.dets(path)
    |> result.map_error(fn(e) {
      on_store_error(
        "cannot open store at " <> path <> ": " <> storage.describe_error(e),
      )
    }),
  )
  let outcome = run(adapter)
  let closed = adapter.close()
  case outcome, closed {
    Error(reason), _ -> Error(reason)
    Ok(_), Error(reason) ->
      Error(on_store_error(
        "cannot close store: " <> storage.describe_error(reason),
      ))
    Ok(value), Ok(_) -> Ok(value)
  }
}
