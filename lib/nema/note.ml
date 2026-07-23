type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Api of Error.t
  | Invalid_data of string

type show = {
  path : string;
  frontmatter : Output.Json.t;
  body : string;
}

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Api error -> Format.pp_print_string ppf error.Error.message
  | Invalid_data message -> Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let invalid_data message =
  Invalid_data (message ^ "; run `nema rebuild`")

let parts_from_source ~path source =
  match Parser.parse source with
  | Error cause ->
      Error
        (invalid_data (Format.asprintf "%s: %a" path Parse_error.pp cause))
  | Ok document ->
      let start = document.body_start in
      let body =
        if start >= String.length source then ""
        else String.sub source start (String.length source - start)
      in
      let frontmatter =
        match document.frontmatter with
        | None -> Output.Json.Null
        | Some frontmatter ->
            Output.Json.Object
              (List.map
                 (fun (key, value) -> (key, Property.yaml_to_json value))
                 frontmatter.fields)
      in
      Ok (frontmatter, body)

let decode_stored_frontmatter ~path = function
  | Db.Value.String text -> (
      match Output.Json.parse text with
      | Ok value -> Ok value
      | Error message ->
          Error
            (invalid_data
               (Printf.sprintf "Document %s has invalid frontmatter JSON: %s"
                  path message)))
  | _ ->
      Error
        (invalid_data
           ("Document " ^ path
          ^ " frontmatter must decode from a STRING column"))

let validated_parts ~path ~source ~frontmatter_value =
  let ( let* ) = Result.bind in
  let* stored_frontmatter = decode_stored_frontmatter ~path frontmatter_value in
  let* parsed_frontmatter, body = parts_from_source ~path source in
  if not (Output.Json.equal stored_frontmatter parsed_frontmatter) then
    Error
      (invalid_data
         ("Document " ^ path
        ^ " frontmatter does not match its persisted source"))
  else Ok (parsed_frontmatter, body)

let aliases_of_frontmatter = function
  | Output.Json.Object fields -> (
      match List.assoc_opt "aliases" fields with
      | Some (Output.Json.String alias) -> [ alias ]
      | Some (Output.Json.List values) ->
          List.filter_map
            (function Output.Json.String alias -> Some alias | _ -> None)
            values
      | Some _ | None -> [])
  | _ -> []

let load_index conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document) RETURN d.path AS path, d.title AS title, d.source AS source, d.frontmatter AS frontmatter ORDER BY path"
      ~decode:
        Db.Decode.
          (tuple2
             (tuple2 (string "path") (string "title"))
             (tuple2 (string "source") (value "frontmatter")))
      ()
  in
  match Db.Connection.query conn q |> db "note resolve index" with
  | Error _ as error -> error
  | Ok rows ->
      let rec decode acc = function
        | [] -> Ok (Resolve.build (List.rev acc))
        | ((path, title), (source, frontmatter_value)) :: rest ->
            let ( let* ) = Result.bind in
            let* path =
              match Filter.normalize_vault_path path with
              | Ok path -> Ok path
              | Error message ->
                  Error
                    (invalid_data
                       (Printf.sprintf "Document path %S is invalid: %s" path
                          message))
            in
            let* frontmatter, _body =
              validated_parts ~path ~source ~frontmatter_value
            in
            let aliases =
              aliases_of_frontmatter frontmatter
              |> List.sort_uniq String.compare
            in
            decode (({ path; title; aliases } : Resolve.document) :: acc) rest
      in
      decode [] rows

let validate_ref ref =
  let windows_drive_absolute =
    String.length ref >= 3
    &&
    match ref.[0] with
    | 'A' .. 'Z' | 'a' .. 'z' ->
        ref.[1] = ':' && (ref.[2] = '/' || ref.[2] = '\\')
    | _ -> false
  in
  let windows_rooted =
    String.length ref > 0 && ref.[0] = '\\'
  in
  if (not (Filename.is_relative ref)) || windows_drive_absolute || windows_rooted
  then
    Error
      (Error.make ~code:Invalid_request
         ~message:"note ref must not be an absolute filesystem path" ())
  else Ok ()

let show_with_index_now conn ~index ~ref =
  match validate_ref ref with
  | Error error -> Error (Api error)
  | Ok () -> (
      match Resolve.resolve_ref index ref with
      | Error `Not_found ->
          Error
            (Api
               (Error.make ~code:Not_found ~message:("note not found: " ^ ref) ()))
      | Error `Ambiguous ->
          Error
            (Api
               (Error.make ~code:Ambiguous_reference
                  ~message:("ambiguous note ref: " ^ ref) ()))
      | Ok path ->
          let q =
            Db.Query.raw
              ~cypher:
                "MATCH (d:Document {path: $path}) RETURN d.source AS source, d.frontmatter AS frontmatter"
              ~params:[ Db.Param.string "path" path ]
              ~decode:Db.Decode.(tuple2 (string "source") (value "frontmatter"))
              ()
          in
          match Db.Connection.query conn q |> db "note show" with
          | Error _ as error -> error
          | Ok [] ->
              Error
                (Api
                   (Error.make ~code:Not_found
                      ~message:("note not found: " ^ ref) ()))
          | Ok [ (source, frontmatter_value) ] ->
              let ( let* ) = Result.bind in
              let* frontmatter, body =
                validated_parts ~path ~source ~frontmatter_value
              in
              Ok { path; frontmatter; body }
          | Ok _ ->
              Error
                (Api
                   (Error.make ~code:Internal_error
                      ~message:"multiple documents for path" ())))

let show_now conn ~ref =
  match load_index conn with
  | Error _ as error -> error
  | Ok index -> show_with_index_now conn ~index ~ref

let show_with_index conn ~index ~ref =
  Eta.Effect.sync_result (fun () -> show_with_index_now conn ~index ~ref)
  |> Eta.Effect.named "nema.note.show"

let show conn ~ref =
  Eta.Effect.sync_result (fun () -> show_now conn ~ref)
  |> Eta.Effect.named "nema.note.show_with_resolution"

let show_to_json record =
  Output.Json.Object
    [
      ("path", Output.Json.String record.path);
      ("frontmatter", record.frontmatter);
      ("body", Output.Json.String record.body);
    ]
