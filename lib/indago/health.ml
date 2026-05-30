let int_query_result conn cypher =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~decode:Db.Decode.(int "count") ())
  |> Result.map (function [ value ] -> Some (Int64.to_int value) | _ -> None)

let section_embedding_coverage conn (config : Embedding_config.t) =
  Db.Connection.query conn
    (Db.Query.raw
       ~cypher:"MATCH (s:Section) RETURN s.embedding_config_hash"
       ~decode:Db.Decode.(value "s.embedding_config_hash")
       ())
  |> Result.map (fun hashes ->
         let valid =
           hashes
           |> List.filter (function
                | Db.Value.String hash -> String.equal hash config.hash
                | _ -> false)
           |> List.length
         in
         (List.length hashes, valid))
