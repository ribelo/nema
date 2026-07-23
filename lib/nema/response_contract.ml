open Output.Json

let ( let* ) = Result.bind

let find name fields = List.assoc_opt name fields

let fields ~context ~required ~optional = function
  | Object values ->
      let allowed = required @ optional in
      let rec check seen = function
        | [] ->
            (match List.find_opt (fun name -> not (List.mem name seen)) required with
            | Some name -> Error (context ^ " is missing field " ^ name)
            | None -> Ok values)
        | (name, _) :: rest when List.mem name seen ->
            Error (context ^ " has duplicate field " ^ name)
        | (name, _) :: _ when not (List.mem name allowed) ->
            Error (context ^ " has unknown field " ^ name)
        | (name, _) :: rest -> check (name :: seen) rest
      in
      check [] values
  | _ -> Error (context ^ " must be an object")

let string fields name =
  match find name fields with
  | Some (String value) -> Ok value
  | _ -> Error (name ^ " must be a string")

let bool fields name =
  match find name fields with
  | Some (Bool _) -> Ok ()
  | _ -> Error (name ^ " must be a boolean")

let int fields name =
  match find name fields with
  | Some (Int value) -> Ok value
  | _ -> Error (name ^ " must be an integer")

let nonnegative_int fields name =
  let* value = int fields name in
  if value < 0 then Error (name ^ " must be non-negative") else Ok ()

let nonnegative_int64 fields name =
  match find name fields with
  | Some (Int value) when value >= 0 -> Ok ()
  | Some (String value) -> (
      match Int64.of_string_opt value with
      | Some value when value >= 0L -> Ok ()
      | _ -> Error (name ^ " must be a non-negative integer"))
  | _ -> Error (name ^ " must be a non-negative integer")

let number fields name =
  match find name fields with
  | Some (Int _ | Float _ | Number _) -> Ok ()
  | _ -> Error (name ^ " must be a number")

let one_of name allowed value =
  if List.mem value allowed then Ok ()
  else Error (name ^ " has unrecognized value " ^ value)

let timestamp fields name =
  let* value = string fields name in
  match Time_util.of_rfc3339 value with
  | Ok _ -> Ok ()
  | Error _ -> Error (name ^ " must be an RFC 3339 UTC timestamp")

let array context validate = function
  | List values ->
      List.fold_left
        (fun result value -> let* () = result in validate value)
        (Ok ()) values
  | _ -> Error (context ^ " must be an array")

let backlinks =
  array "backlinks" (fun value ->
      let* fields =
        fields ~context:"backlink"
          ~required:[ "document_path"; "document_title" ] ~optional:[] value
      in
      let* _ = string fields "document_path" in
      let* _ = string fields "document_title" in
      Ok ())

let search_hit ranking value =
  let required =
    [
      "search_chunk_id";
      "section_id";
      "document_path";
      "document_title";
      "stale";
      "heading";
      "heading_breadcrumb";
      "byte_start";
      "byte_end";
      "text";
      "backlinks";
      ranking;
    ]
  in
  let* values = fields ~context:"search hit" ~required ~optional:[] value in
  let* _ = string values "search_chunk_id" in
  let* _ = string values "section_id" in
  let* _ = string values "document_path" in
  let* _ = string values "document_title" in
  let* () = bool values "stale" in
  let* _ = string values "heading" in
  let* _ = string values "heading_breadcrumb" in
  let* start = int values "byte_start" in
  let* stop = int values "byte_end" in
  let* _ = string values "text" in
  let* () = number values ranking in
  if start < 0 || stop < start then Error "search hit byte range is invalid"
  else
    match find "backlinks" values with
    | Some value -> backlinks value
    | None -> assert false

let target = function
  | Null -> Ok ()
  | value ->
      let* values =
        fields ~context:"link target" ~required:[ "document_path" ]
          ~optional:[ "section_id"; "block_id" ] value
      in
      let* _ = string values "document_path" in
      let* () =
        match find "section_id" values with
        | None -> Ok ()
        | Some (String _) -> Ok ()
        | Some _ -> Error "section_id must be a string"
      in
      match find "block_id" values with
      | None -> Ok ()
      | Some (String _) -> Ok ()
      | Some _ -> Error "block_id must be a string"

let graph_row path value =
  let required =
    match path with
    | "/graph/links" -> [ "reference_id"; "kind"; "raw_target"; "resolved"; "target" ]
    | "/graph/backlinks" -> [ "reference_id"; "kind"; "source_document_path" ]
    | "/graph/tagged" -> [ "document_path"; "tag" ]
    | "/graph/orphans" -> [ "document_path" ]
    | "/graph/neighborhood" -> [ "document_path"; "distance" ]
    | _ -> assert false
  in
  let* values = fields ~context:"graph row" ~required ~optional:[] value in
  let* () =
    List.fold_left
      (fun result name ->
        let* () = result in
        if name = "resolved" || name = "target" || name = "distance" then Ok ()
        else let* _ = string values name in Ok ())
      (Ok ()) required
  in
  match path with
  | "/graph/links" ->
      let* () = bool values "resolved" in
      target (Option.get (find "target" values))
  | "/graph/neighborhood" ->
      let* distance = int values "distance" in
      if distance < 0 then Error "distance must be non-negative" else Ok ()
  | _ -> Ok ()

let note value =
  let* values =
    fields ~context:"note response" ~required:[ "path"; "frontmatter"; "body" ]
      ~optional:[] value
  in
  let* _ = string values "path" in
  let* _ = string values "body" in
  Ok ()

let check value =
  let* values =
    fields ~context:"health check"
      ~required:[ "id"; "status"; "severity"; "message"; "remediation" ]
      ~optional:[] value
  in
  let* _ = string values "id" in
  let* status = string values "status" in
  let* () = one_of "check status" [ "healthy"; "unhealthy"; "skipped" ] status in
  let* _ = string values "severity" in
  let* _ = string values "message" in
  let* _ = string values "remediation" in
  Ok ()

let health value =
  let* values =
    fields ~context:"health response"
      ~required:[ "pid"; "instance_id"; "ready"; "corpus"; "watcher"; "embedding"; "checks" ]
      ~optional:[] value
  in
  let* pid = int values "pid" in
  let* _ = string values "instance_id" in
  let* () = bool values "ready" in
  let* corpus =
    fields ~context:"health corpus"
      ~required:[ "status"; "generation"; "current_documents"; "stale_documents"; "unindexed_documents" ]
      ~optional:[ "last_error" ] (Option.get (find "corpus" values))
  in
  let* corpus_status = string corpus "status" in
  let* () = one_of "corpus status" [ "healthy"; "degraded"; "unavailable" ] corpus_status in
  let* () = nonnegative_int64 corpus "generation" in
  let* () = nonnegative_int corpus "current_documents" in
  let* () = nonnegative_int corpus "stale_documents" in
  let* () = nonnegative_int corpus "unindexed_documents" in
  let* () =
    match find "last_error" corpus with
    | None | Some (String _) -> Ok ()
    | Some _ -> Error "corpus last_error must be a string"
  in
  let* watcher =
    fields ~context:"health watcher" ~required:[ "status" ]
      ~optional:[ "last_event_at"; "last_error" ] (Option.get (find "watcher" values))
  in
  let* watcher_status = string watcher "status" in
  let* () = one_of "watcher status" [ "healthy"; "degraded" ] watcher_status in
  let* () =
    match find "last_event_at" watcher with
    | None -> Ok ()
    | Some _ -> timestamp watcher "last_event_at"
  in
  let* () =
    match find "last_error" watcher with
    | None | Some (String _) -> Ok ()
    | Some _ -> Error "watcher last_error must be a string"
  in
  let* embedding =
    fields ~context:"health embedding"
      ~required:[ "status"; "covered_chunks"; "total_chunks"; "queue_size"; "worker_state" ]
      ~optional:[ "next_batch_at"; "last_error" ] (Option.get (find "embedding" values))
  in
  let* embedding_status = string embedding "status" in
  let* () = one_of "embedding status" [ "ready"; "incomplete"; "unavailable" ] embedding_status in
  let* () = nonnegative_int embedding "covered_chunks" in
  let* () = nonnegative_int embedding "total_chunks" in
  let* () = nonnegative_int embedding "queue_size" in
  let* worker = string embedding "worker_state" in
  let* () = one_of "worker_state" [ "idle"; "waiting"; "running"; "backoff"; "unavailable" ] worker in
  let* () =
    match find "next_batch_at" embedding with
    | None -> Ok ()
    | Some _ -> timestamp embedding "next_batch_at"
  in
  let* () =
    match find "last_error" embedding with
    | None | Some (String _) -> Ok ()
    | Some _ -> Error "embedding last_error must be a string"
  in
  let* () =
    match find "checks" values with Some checks -> array "checks" check checks | None -> assert false
  in
  let covered = match find "covered_chunks" embedding with Some (Int n) -> n | _ -> assert false in
  let total = match find "total_chunks" embedding with Some (Int n) -> n | _ -> assert false in
  if pid <= 0 then Error "pid must be positive"
  else if covered > total then Error "covered_chunks must not exceed total_chunks"
  else Ok ()

let job kind value =
  let* parsed = Service_state.job_of_json value in
  let actual =
    match Service_state.kind parsed with Sync -> "sync" | Rebuild -> "rebuild"
  in
  if actual = kind then Ok ()
  else Error ("job kind must be " ^ kind)

let acceptance kind value =
  let* values =
    fields ~context:"job acceptance" ~required:[ "kind"; "id"; "state" ]
      ~optional:[] value
  in
  let* actual_kind = string values "kind" in
  let* id = string values "id" in
  let* state = string values "state" in
  let* () = one_of "job state" [ "accepted"; "running" ] state in
  if actual_kind <> kind then Error ("job kind must be " ^ kind)
  else if id = "" then Error "job id must not be empty"
  else Ok ()

let validate ~path ~status value =
  if status < 200 || status >= 300 then Ok ()
  else
    match path with
    | ("/search" | "/query") when status = 200 ->
        array "search response" (search_hit "score") value
    | "/vsearch" when status = 200 ->
        array "search response" (search_hit "distance") value
    | "/health" when status = 200 -> health value
    | "/note/show" when status = 200 -> note value
    | "/cypher" when status = 200 ->
        array "Cypher response"
          (function
            | Object _ -> Ok ()
            | _ -> Error "Cypher row must be an object")
          value
    | ("/graph/links" | "/graph/backlinks" | "/graph/tagged" | "/graph/orphans" | "/graph/neighborhood") as graph ->
        if status = 200 then array "graph response" (graph_row graph) value
        else Error (Printf.sprintf "unexpected HTTP %d for %s" status path)
    | "/sync" when status = 202 -> acceptance "sync" value
    | "/rebuild" when status = 202 -> acceptance "rebuild" value
    | path when status = 200 && String.starts_with ~prefix:"/sync/" path ->
        job "sync" value
    | path when status = 200 && String.starts_with ~prefix:"/rebuild/" path ->
        job "rebuild" value
    | _ -> Error (Printf.sprintf "unrecognized successful endpoint response: HTTP %d %s" status path)

type health_response = {
  body : Output.Json.t;
  pid : int;
  instance_id : string;
  ready : bool;
}

type health_response_error =
  | Http_error of Error.t
  | Invalid_response of string

let decode_health_response ~status body =
  match Error.decode_http_response ~status body with
  | Error message -> Error (Invalid_response message)
  | Ok (Error.Http_error error) -> Error (Http_error error)
  | Ok (Error.Http_success body) -> (
      match validate ~path:"/health" ~status body with
      | Error message -> Error (Invalid_response message)
      | Ok () -> (
          match Health.decode_instance_status body with
          | Error message -> Error (Invalid_response message)
          | Ok (pid, instance_id, ready) ->
              Ok { body; pid; instance_id; ready }))

let decode_health_response_body ~status body =
  match Output.Json.parse body with
  | Error message -> Error (Invalid_response message)
  | Ok body -> decode_health_response ~status body
