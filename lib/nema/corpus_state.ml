type recovery_phase = Recover_starting | Recover_serving

type unavailability =
  | Vault_unavailable of {
      message : string;
      recover_to : recovery_phase;
    }
  | Rebuild_required of string
  | Corpus_unavailable of string

type availability =
  | Starting
  | Serving
  | Rebuilding
  | Unavailable of unavailability

type t = {
  mutable availability : availability;
  mutable rebuild_health : Health.t option;
  mutable health_snapshot : Health.t option;
  unindexed : (string, string) Hashtbl.t;
  reconciliation_errors : (string, string) Hashtbl.t;
  mutable last_error : string option;
  mutable tag_catalog : Tag_catalog.t;
  mutable resolve_index : (Resolve.index, string) result;
}

let create ?rebuild_required ~resolve_index () =
  {
    availability =
      (match rebuild_required with
      | None -> Starting
      | Some message -> Unavailable (Rebuild_required message));
    rebuild_health = None;
    health_snapshot = None;
    unindexed = Hashtbl.create 16;
    reconciliation_errors = Hashtbl.create 16;
    last_error = None;
    tag_catalog = Tag_catalog.empty ();
    resolve_index;
  }

let availability t = t.availability
let set_availability t availability = t.availability <- availability
let ready t = match t.availability with Serving -> true | _ -> false
let rebuilding t = match t.availability with Rebuilding -> true | _ -> false

let rebuild_required_reason t =
  match t.availability with
  | Unavailable (Rebuild_required message) -> Some message
  | Starting | Serving | Rebuilding
  | Unavailable (Vault_unavailable _ | Corpus_unavailable _) -> None

let vault_is_unavailable t =
  match t.availability with
  | Unavailable (Vault_unavailable _) -> true
  | Starting | Serving | Rebuilding
  | Unavailable (Rebuild_required _ | Corpus_unavailable _) -> false

let mark_vault_unavailable t message =
  let recover_to =
    match t.availability with
    | Serving -> Recover_serving
    | Unavailable (Vault_unavailable { recover_to; _ }) -> recover_to
    | Starting | Rebuilding
    | Unavailable (Rebuild_required _ | Corpus_unavailable _) -> Recover_starting
  in
  t.availability <- Unavailable (Vault_unavailable { message; recover_to })

let clear_vault_unavailable t =
  match t.availability with
  | Unavailable (Vault_unavailable { recover_to = Recover_serving; _ }) ->
      t.availability <- Serving
  | Unavailable (Vault_unavailable { recover_to = Recover_starting; _ }) ->
      t.availability <- Starting
  | Starting | Serving | Rebuilding
  | Unavailable (Rebuild_required _ | Corpus_unavailable _) -> ()

let mark_corpus_unavailable t message =
  match t.availability with
  | Unavailable (Vault_unavailable _ | Rebuild_required _) -> ()
  | Starting | Serving | Rebuilding | Unavailable (Corpus_unavailable _) ->
      t.availability <- Unavailable (Corpus_unavailable message)

let rebuild_health t = t.rebuild_health
let set_rebuild_health t health = t.rebuild_health <- health
let health_snapshot t = t.health_snapshot
let set_health_snapshot t health = t.health_snapshot <- Some health
let unindexed_count t = Hashtbl.length t.unindexed

let reconciliation_errors t =
  Hashtbl.to_seq t.reconciliation_errors |> List.of_seq
  |> List.sort (fun (path1, _) (path2, _) -> String.compare path1 path2)

let last_error t = t.last_error
let set_last_error t error = t.last_error <- error

let refresh_last_error t =
  t.last_error <-
    (match reconciliation_errors t with
    | [] -> None
    | (path, message) :: _ -> Some (path ^ ": " ^ message))

let clear_errors t =
  Hashtbl.clear t.unindexed;
  Hashtbl.clear t.reconciliation_errors;
  t.last_error <- None

let record_unindexed t ~path ~message =
  Hashtbl.replace t.unindexed path message;
  Hashtbl.replace t.reconciliation_errors path message;
  refresh_last_error t

let record_stale t ~path ~message =
  Hashtbl.remove t.unindexed path;
  Hashtbl.replace t.reconciliation_errors path message;
  refresh_last_error t

let clear_path t path =
  Hashtbl.remove t.unindexed path;
  Hashtbl.remove t.reconciliation_errors path;
  refresh_last_error t

let has_path_problem t path =
  Hashtbl.mem t.unindexed path || Hashtbl.mem t.reconciliation_errors path

let tag_catalog_copy t = Tag_catalog.copy t.tag_catalog
let set_tag_catalog t catalog = t.tag_catalog <- catalog
let resolve_index t = t.resolve_index

let publish_projection t ~tag_catalog ~resolve_index =
  t.tag_catalog <- tag_catalog;
  t.resolve_index <- Ok resolve_index
