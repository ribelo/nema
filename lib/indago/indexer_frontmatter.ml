let json = function
  | None -> Output.Json.Object [ ("raw", String ""); ("fields", Object []) ]
  | Some (frontmatter : Ast.frontmatter) ->
      Output.Json.Object
        [
          ("raw", String frontmatter.raw);
          ( "fields",
            Object
              (List.map
                 (fun (key, value) -> (key, Json_view.yaml value))
                 frontmatter.fields) );
        ]

let json_string frontmatter = Output.Json.to_string (json frontmatter)
