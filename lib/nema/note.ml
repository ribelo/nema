type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Api of Error.t

type show = {
  path : string;
  frontmatter : Output.Json.t;
  body : string;
}

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Api error -> Format.pp_print_string ppf error.Error.message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let aliases_from_property_value = function
  | Db.Value.String text -> (
      match Output.Json.parse text with
      | Ok (Output.Json.String alias) -> [ alias ]
      | Ok (Output.Json.List values) ->
          List.filter_map
            (function Output.Json.String alias -> Some alias | _ -> None)
            values
      | _ -> [])
  | _ -> []

let load_index conn =
  let q =
    Db.Query.raw
      ~cypher:
        "MATCH (d:Document)\n\
OPTIONAL MATCH (d)-[:HasProperty]->(p:Property)\n\
WHERE p IS NULL\n\
   OR (p.origin = 'frontmatter'\n\
       AND p.value_type = 'string'\n\
       AND (p.path = '/aliases' OR p.path STARTS WITH '/aliases/'))\n\
RETURN d.path AS path, d.title AS title, collect(p.value) AS alias_values"
      ~decode:
        Db.Decode.(
          tuple3 (string "path") (string "title") (value "alias_values"))
      ()
  in
  match Db.Connection.query conn q |> db "note resolve index" with
  | Error _ as error -> error
  | Ok rows ->
      Ok
        (Resolve.build
           (List.map
              (fun (path, title, alias_values) ->
                let aliases =
                  match alias_values with
                  | Db.Value.List values ->
                      values
                      |> List.concat_map aliases_from_property_value
                      |> List.sort_uniq String.compare
                  | other -> aliases_from_property_value other
                in
                ({ path; title; aliases } : Resolve.document))
              rows))

let body_after_frontmatter source =
  match Parser.parse source with
  | Error _ -> source
  | Ok document ->
      let start = document.body_start in
      if start >= String.length source then ""
      else String.sub source start (String.length source - start)

let validate_ref ref =
  if Filename.is_relative ref then Ok ()
  else
    Error
      (Error.make ~code:Invalid_request
         ~message:"note ref must not be an absolute filesystem path" ())

let show conn ~ref =
  match validate_ref ref with
  | Error error -> Error (Api error)
  | Ok () ->
    match load_index conn with
    | Error _ as error -> error
    | Ok index -> (
        match Resolve.resolve_ref index ref with
        | Error `Not_found ->
            Error
              (Api
                 (Error.make ~code:Not_found
                    ~message:("note not found: " ^ ref) ()))
        | Error `Ambiguous ->
            Error
              (Api
                 (Error.make ~code:Ambiguous_reference
                    ~message:("ambiguous note ref: " ^ ref) ()))
        | Ok path -> (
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
                let frontmatter =
                  match frontmatter_value with
                  | Db.Value.Null -> Output.Json.Null
                  | Db.Value.String text when String.trim text = "" || text = "null"
                    ->
                      Output.Json.Null
                  | Db.Value.String text -> (
                      match Output.Json.parse text with
                      | Ok json -> json
                      | Error _ -> Output.Json.String text)
                  | value -> Db.value_to_json value
                in
                Ok
                  {
                    path;
                    frontmatter;
                    body = body_after_frontmatter source;
                  }
            | Ok _ ->
                Error
                  (Api
                     (Error.make ~code:Internal_error
                        ~message:"multiple documents for path" ()))))

let show_to_json record =
  Output.Json.Object
    [
      ("path", Output.Json.String record.path);
      ("frontmatter", record.frontmatter);
      ("body", Output.Json.String record.body);
    ]
