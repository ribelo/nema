type job_kind = Sync | Rebuild
type graph_op = Links | Backlinks | Neighborhood of int

type route =
  | Health
  | Search of {
      mode : Search.mode;
      query : string;
      top : int;
      filter : Filter.t option;
    }
  | Accept_job of job_kind
  | Job_status of { kind : job_kind; id : string }
  | Note_show of string
  | Cypher of { query : string; params : Db.Param.t list }
  | Graph_ref of { op : graph_op; ref_ : string }
  | Graph_tagged of string
  | Graph_orphans

let invalid message = Error.make ~code:Error.Invalid_request ~message ()

let parse_json_body request =
  Eta_http.Server.Body.read_all (Eta_http.Server.Request.body request)
  |> Eta.Effect.map (fun bytes ->
         let text = String.trim (Bytes.to_string bytes) in
         if text = "" then Error (invalid "request body is required")
         else
           match Output.Json.parse text with
           | Ok json -> Ok json
           | Error message -> Error (invalid ("invalid JSON body: " ^ message)))

let with_json_body request ~allowed decode =
  parse_json_body request
  |> Eta.Effect.map (fun body ->
         Result.bind body (fun body ->
             Result.bind
               (Request_contract.validate_object_members ~allowed body)
               decode))

let decode_search mode body =
  let ( let* ) = Result.bind in
  let* query = Request_contract.require_string body "query" in
  let* top = Request_contract.optional_positive_int body "top" ~default:20 in
  let candidate_error =
    match Search.candidate_depth ~top ~eligible:0 with
    | Ok _ -> None
    | Error (Search.Api error) -> Some error
    | Error error ->
        Some (invalid (Search.show_error error))
  in
  let filter =
    match Request_contract.field "filter" body with
    | None -> Ok None
    | Some value ->
        Filter.parse (Some value)
        |> Result.map_error (fun message -> invalid message)
  in
  match (candidate_error, filter) with
  | Some error, _ -> Error error
  | None, Error error -> Error error
  | None, Ok filter -> Ok (Search { mode; query; top; filter })

let decode_empty route body =
  Result.map (fun () -> route) (Request_contract.require_empty_object body)

let decode_ref make body =
  let ( let* ) = Result.bind in
  let* ref_ = Request_contract.require_string body "ref" in
  let* () = Note.validate_ref ref_ in
  Ok (make ref_)

let decode_graph_ref op body =
  let ( let* ) = Result.bind in
  let* ref_ = Request_contract.require_string body "ref" in
  let* () = Note.validate_ref ref_ in
  let* op =
    match op with
    | `Links -> Ok Links
    | `Backlinks -> Ok Backlinks
    | `Neighborhood ->
        Request_contract.optional_positive_int body "depth" ~default:1
        |> Result.map (fun depth -> Neighborhood depth)
  in
  Ok (Graph_ref { op; ref_ })

let decode request =
  let method_ = String.uppercase_ascii request.Eta_http.Server.Request.method_ in
  let path = request.path in
  match (method_, path) with
  | "GET", "/health" -> Eta.Effect.pure (Ok Health)
  | "POST", "/search" ->
      with_json_body request ~allowed:[ "query"; "top"; "filter" ]
        (decode_search Search.Bm25)
  | "POST", "/vsearch" ->
      with_json_body request ~allowed:[ "query"; "top"; "filter" ]
        (decode_search Search.Vector)
  | "POST", "/query" ->
      with_json_body request ~allowed:[ "query"; "top"; "filter" ]
        (decode_search Search.Hybrid)
  | "POST", "/sync" ->
      with_json_body request ~allowed:[] (decode_empty (Accept_job Sync))
  | "POST", "/rebuild" ->
      with_json_body request ~allowed:[] (decode_empty (Accept_job Rebuild))
  | "GET", path when String.starts_with ~prefix:"/sync/" path ->
      let id = String.sub path 6 (String.length path - 6) in
      Eta.Effect.pure (Ok (Job_status { kind = Sync; id }))
  | "GET", path when String.starts_with ~prefix:"/rebuild/" path ->
      let id = String.sub path 9 (String.length path - 9) in
      Eta.Effect.pure (Ok (Job_status { kind = Rebuild; id }))
  | "POST", "/note/show" ->
      with_json_body request ~allowed:[ "ref" ] (decode_ref (fun ref_ -> Note_show ref_))
  | "POST", "/cypher" ->
      with_json_body request ~allowed:[ "query"; "params" ] (fun body ->
          let ( let* ) = Result.bind in
          let* query = Request_contract.require_string body "query" in
          let* params = Request_contract.cypher_params body in
          Ok (Cypher { query; params }))
  | "POST", "/graph/links" ->
      with_json_body request ~allowed:[ "ref" ] (decode_graph_ref `Links)
  | "POST", "/graph/backlinks" ->
      with_json_body request ~allowed:[ "ref" ] (decode_graph_ref `Backlinks)
  | "POST", "/graph/neighborhood" ->
      with_json_body request ~allowed:[ "ref"; "depth" ]
        (decode_graph_ref `Neighborhood)
  | "POST", "/graph/tagged" ->
      with_json_body request ~allowed:[ "tag" ] (fun body ->
          let ( let* ) = Result.bind in
          let* tag = Request_contract.require_string body "tag" in
          let* () = Graph_query.validate_tag tag in
          Ok (Graph_tagged tag))
  | "POST", "/graph/orphans" ->
      with_json_body request ~allowed:[] (decode_empty Graph_orphans)
  | _ ->
      Eta.Effect.pure
        (Error (Error.make ~code:Error.Not_found ~message:"route not found" ()))
