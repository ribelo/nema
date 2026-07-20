type code =
  | Invalid_request
  | Not_found
  | Ambiguous_reference
  | Cypher_not_read_only
  | Cypher_timeout
  | Embedding_incomplete
  | Embedding_provider_unavailable
  | Rebuild_required
  | Rebuild_in_progress
  | Service_unavailable
  | Internal_error

type t = {
  code : code;
  message : string;
  details : Output.Json.t;
}

type decoded_http_response =
  | Http_success of Output.Json.t
  | Http_error of t

let code_to_string = function
  | Invalid_request -> "invalid_request"
  | Not_found -> "not_found"
  | Ambiguous_reference -> "ambiguous_reference"
  | Cypher_not_read_only -> "cypher_not_read_only"
  | Cypher_timeout -> "cypher_timeout"
  | Embedding_incomplete -> "embedding_incomplete"
  | Embedding_provider_unavailable -> "embedding_provider_unavailable"
  | Rebuild_required -> "rebuild_required"
  | Rebuild_in_progress -> "rebuild_in_progress"
  | Service_unavailable -> "service_unavailable"
  | Internal_error -> "internal_error"

let code_of_string = function
  | "invalid_request" -> Some Invalid_request
  | "not_found" -> Some Not_found
  | "ambiguous_reference" -> Some Ambiguous_reference
  | "cypher_not_read_only" -> Some Cypher_not_read_only
  | "cypher_timeout" -> Some Cypher_timeout
  | "embedding_incomplete" -> Some Embedding_incomplete
  | "embedding_provider_unavailable" -> Some Embedding_provider_unavailable
  | "rebuild_required" -> Some Rebuild_required
  | "rebuild_in_progress" -> Some Rebuild_in_progress
  | "service_unavailable" -> Some Service_unavailable
  | "internal_error" -> Some Internal_error
  | _ -> None

let http_status = function
  | Invalid_request | Ambiguous_reference | Cypher_not_read_only -> 400
  | Not_found -> 404
  | Embedding_incomplete | Rebuild_required -> 409
  | Embedding_provider_unavailable | Rebuild_in_progress | Service_unavailable
    ->
      503
  | Cypher_timeout -> 504
  | Internal_error -> 500

let cli_exit = function
  | Invalid_request | Not_found | Ambiguous_reference | Cypher_not_read_only ->
      64
  | Embedding_incomplete | Rebuild_required -> 65
  | Embedding_provider_unavailable | Rebuild_in_progress | Service_unavailable
  | Cypher_timeout ->
      69
  | Internal_error -> 70

let exit_status code =
  match cli_exit code with
  | 0 -> Output.Exit.Ok
  | 64 -> Output.Exit.Usage_error
  | 65 -> Output.Exit.State_error
  | 69 -> Output.Exit.Unavailable
  | _ -> Output.Exit.Internal_error

let make ?(details = Output.Json.Null) ~code ~message () =
  { code; message; details }

let to_json error =
  Output.Json.Object
    [
      ("code", Output.Json.String (code_to_string error.code));
      ("message", Output.Json.String error.message);
      ("details", error.details);
    ]

let envelope error = Output.Json.Object [ ("error", to_json error) ]

let of_json = function
  | Output.Json.Object fields -> (
      let find key =
        List.find_map
          (fun (name, value) -> if name = key then Some value else None)
          fields
      in
      let field_names = List.map fst fields |> List.sort String.compare in
      match (field_names, find "code", find "message", find "details") with
      | ( [ "code"; "details"; "message" ],
          Some (Output.Json.String code),
          Some (Output.Json.String message),
          Some details ) -> (
          match code_of_string code with
          | None -> Error ("unknown error code: " ^ code)
          | Some code -> Ok { code; message; details })
      | _ ->
          Error
            "error object must contain exactly string code, string message, and details")
  | _ -> Error "error must be a JSON object"

let decode_http_response ~status json =
  match json with
  | Output.Json.Object [ ("error", error_json) ] -> (
      match of_json error_json with
      | Error _ as error -> error
      | Ok error ->
          let expected = http_status error.code in
          if status = expected then Ok (Http_error error)
          else
            Error
              (Printf.sprintf
                 "service error %s used HTTP %d; expected HTTP %d"
                 (code_to_string error.code) status expected))
  | Output.Json.Object fields
    when List.exists (fun (name, _) -> name = "error") fields ->
      Error "service error envelope must contain exactly one error field"
  | _ when status >= 200 && status < 300 -> Ok (Http_success json)
  | _ ->
      Error
        (Printf.sprintf "service returned HTTP %d without an error envelope" status)
