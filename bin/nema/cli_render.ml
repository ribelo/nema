open Nema

let render_json ~json ~pretty value =
  let mode =
    Output.Mode.resolve
      ~json:(if json then Some true else None)
      ~pretty:(if pretty then Some true else None)
      ()
  in
  Output.Json.to_string ~pretty:(mode = Output.Mode.Pretty) value

let print_json_record ~json ~pretty record =
  print_endline (render_json ~json ~pretty record)

let summary_json (summary : Indexer.summary) =
  Output.Json.Object
    [
      ("files_scanned", Int summary.files_scanned);
      ("files_indexed", Int summary.files_indexed);
      ("files_skipped", Int summary.files_skipped);
      ("files_deleted", Int summary.files_deleted);
      ("files_failed", Int summary.files_failed);
    ]

let drift_summary_json (summary : Indexer.drift_summary) =
  Output.Json.Object
    [
      ("files_scanned", Int summary.files_scanned);
      ("files_current", Int summary.files_current);
      ("files_new", Int summary.files_new);
      ("files_changed", Int summary.files_changed);
      ("files_deleted", Int summary.files_deleted);
      ("files_failed", Int summary.files_failed);
    ]

let embedding_summary_json (summary : Indexer.embedding_summary) =
  Output.Json.Object
    [
      ("sections_scanned", Int summary.sections_scanned);
      ("sections_embedded", Int summary.sections_embedded);
      ("sections_skipped", Int summary.sections_skipped);
      ("sections_failed", Int summary.sections_failed);
    ]

let embedding_coverage_json ~total ~valid =
  Output.Json.Object
    [
      ("sections_total", Int total);
      ("sections_current", Int valid);
      ("sections_stale", Int (max 0 (total - valid)));
    ]

let sync_record ~mode ?stale ?drift ?summary ?embedding () =
  let fields =
    [
    ("kind", Output.Json.String "sync");
    ("mode", String mode);
    ]
  in
  let fields =
    match stale with None -> fields | Some stale -> fields @ [ ("stale", Bool stale) ]
  in
  let fields =
    match drift with None -> fields | Some drift -> fields @ [ ("drift", drift_summary_json drift) ]
  in
  let fields =
    match summary with None -> fields | Some summary -> fields @ [ ("summary", summary) ]
  in
  let fields =
    match embedding with
    | None -> fields
    | Some embedding -> fields @ [ ("embedding", embedding) ]
  in
  Output.Json.Object fields

let search_hit_json score (hit : Search.hit) =
  Output.Json.Object
    [
      ("kind", String "hit");
      ("score", Float score);
      ("section_id", String hit.section_id);
      ("note_id", String hit.note_id);
      ("note_title", String hit.note_title);
      ("note_path", String hit.note_path);
      ("heading", String hit.heading);
      ("heading_breadcrumb", String hit.heading_breadcrumb);
      ("byte_start", Int hit.byte_start);
      ("byte_end", Int hit.byte_end);
      ("text", String hit.text);
      ( "backlinks",
        List
          (List.map
             (fun (note_id, note_title) ->
               Output.Json.Object
                 [ ("note_id", String note_id); ("note_title", String note_title) ])
             hit.backlinks) );
    ]

let graph_record kind fields =
  Output.Json.Object (("kind", Output.Json.String kind) :: fields)

let doctor_status_string = function
  | `Healthy -> "healthy"
  | `Unhealthy -> "unhealthy"
  | `Skipped -> "skipped"

let doctor_severity_string = function
  | `Info -> "info"
  | `Warning -> "warning"
  | `Critical -> "critical"

let doctor_record ~id ~status ~severity ~message ~remediation =
  Output.Json.Object
    [
      ("kind", String "check");
      ("id", String id);
      ("status", String (doctor_status_string status));
      ("severity", String (doctor_severity_string severity));
      ("message", String message);
      ("remediation", String remediation);
    ]

let row_json row =
  Output.Json.Object (List.map (fun (key, value) -> (key, Db.value_to_json value)) row)

let string_of_db_value value =
  Output.Json.to_string (Db.value_to_json value)

let display_width = Unicode_string.display_width

let print_cypher_table columns rows =
  let table_rows =
    rows
    |> List.map (fun row ->
           columns
           |> List.map (fun column ->
                  match List.assoc_opt column row with
                  | None -> ""
                  | Some value -> string_of_db_value value))
  in
  let widths =
    columns
    |> List.mapi (fun index column ->
           List.fold_left
             (fun width row ->
               match List.nth_opt row index with
               | None -> width
               | Some value -> max width (display_width value))
             (display_width column) table_rows)
  in
  let render_row row =
    row
    |> List.mapi (fun index value ->
           value ^ String.make (List.nth widths index - display_width value) ' ')
    |> String.concat "  "
  in
  print_endline (render_row columns);
  print_endline
    (widths |> List.map (fun width -> String.make width '-') |> String.concat "  ");
  List.iter (fun row -> print_endline (render_row row)) table_rows

let cypher_param_of_field (name, value) =
  match Note.to_db_value value with
  | Db.Value.Null -> Db.Param.null name
  | Db.Value.Bool value -> Db.Param.bool name value
  | Db.Value.Int value -> Db.Param.int name value
  | Db.Value.Float value -> Db.Param.float name value
  | Db.Value.String value -> Db.Param.string name value
  | Db.Value.List values -> Db.Param.list name values
  | Db.Value.Map fields -> Db.Param.map name fields
  | Db.Value.Struct fields -> Db.Param.struct_ name fields
  | Db.Value.Node _ | Db.Value.Rel _ | Db.Value.Path _ ->
      invalid_arg "cypher params cannot contain graph values"

let parse_cypher_params flags =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | flag :: rest -> (
        match Note.parse_frontmatter_flag flag with
        | Error error -> Error (Note.show_error error)
        | Ok field -> loop (cypher_param_of_field field :: acc) rest)
  in
  loop [] flags
