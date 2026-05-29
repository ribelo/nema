type error =
  | Db_error of {
      operation : string;
      cause : Eta_ladybug.error;
    }
  | Invalid_value of string

let pp_error ppf = function
  | Db_error { operation; cause } ->
      Format.fprintf ppf "%s: %a" operation Eta_ladybug.pp_error cause
  | Invalid_value message -> Format.pp_print_string ppf message

let show_error error = Format.asprintf "%a" pp_error error

let db operation = function
  | Ok value -> Ok value
  | Error cause -> Error (Db_error { operation; cause })

let pair_query conn operation cypher params =
  Db.Connection.query conn
    (Db.Query.raw ~cypher ~params
       ~decode:Db.Decode.(tuple2 (string "id") (string "edge_kind"))
       ())
  |> db operation

let links conn ~note_id =
  let params = [ Db.Param.string "note_id" note_id ] in
  let queries =
    [
      ( "read LinksTo edges",
        "MATCH (:Note {id: $note_id})-[:LinksTo]->(target:Note) RETURN target.id AS id, 'links_to' AS edge_kind" );
      ( "read Embeds edges",
        "MATCH (:Note {id: $note_id})-[:Embeds]->(target:Note) RETURN target.id AS id, 'embeds' AS edge_kind" );
      ( "read LinksToSection edges",
        "MATCH (:Note {id: $note_id})-[:LinksToSection]->(target:Section) RETURN target.note_id AS id, 'links_to_section' AS edge_kind" );
      ( "read LinksToBlock edges",
        "MATCH (:Note {id: $note_id})-[:LinksToBlock]->(target:Block) RETURN target.note_id AS id, 'links_to_block' AS edge_kind" );
    ]
  in
  List.fold_left
    (fun result (operation, cypher) ->
      match result with
      | Error _ as error -> error
      | Ok rows ->
          pair_query conn operation cypher params
          |> Result.map (fun next -> rows @ next))
    (Ok []) queries

let backlinks conn ~note_id =
  let params = [ Db.Param.string "note_id" note_id ] in
  let queries =
    [
      ( "read LinksTo backlinks",
        "MATCH (source:Note)-[:LinksTo]->(:Note {id: $note_id}) RETURN source.id AS id, 'links_to' AS edge_kind" );
      ( "read Embeds backlinks",
        "MATCH (source:Note)-[:Embeds]->(:Note {id: $note_id}) RETURN source.id AS id, 'embeds' AS edge_kind" );
      ( "read LinksToSection backlinks",
        "MATCH (source:Note)-[:LinksToSection]->(:Section {note_id: $note_id}) RETURN source.id AS id, 'links_to_section' AS edge_kind" );
      ( "read LinksToBlock backlinks",
        "MATCH (source:Note)-[:LinksToBlock]->(:Block {note_id: $note_id}) RETURN source.id AS id, 'links_to_block' AS edge_kind" );
    ]
  in
  List.fold_left
    (fun result (operation, cypher) ->
      match result with
      | Error _ as error -> error
      | Ok rows ->
          pair_query conn operation cypher params
          |> Result.map (fun next -> rows @ next))
    (Ok []) queries

let tagged conn ~tag =
  let cypher =
    "MATCH (n:Note)-[:Tagged]->(:Tag {name: $tag}) RETURN n.id AS id"
  in
  Db.Connection.query conn
    (Db.Query.raw ~cypher
       ~params:[ Db.Param.string "tag" tag ]
       ~decode:Db.Decode.(string "id")
       ())
  |> db "read tagged notes"

let note_ids conn =
  Db.Connection.query conn
    (Db.Query.raw ~cypher:"MATCH (n:Note) RETURN n.id AS id"
       ~decode:Db.Decode.(string "id") ())
  |> db "read Note ids"

let has_edges conn note_id =
  match (links conn ~note_id, backlinks conn ~note_id) with
  | Ok [], Ok [] -> Ok false
  | Ok _, Ok _ -> Ok true
  | Error _ as error, _ | _, (Error _ as error) -> error

let orphans conn () =
  match note_ids conn with
  | Error _ as error -> error
  | Ok ids ->
      List.fold_left
        (fun result note_id ->
          match result with
          | Error _ as error -> error
          | Ok acc -> (
              match has_edges conn note_id with
              | Error _ as error -> error
              | Ok true -> Ok acc
              | Ok false -> Ok (note_id :: acc)))
        (Ok []) ids
  |> Result.map List.rev

let unique_sorted pairs =
  pairs |> List.sort_uniq (fun (left_id, _) (right_id, _) -> String.compare left_id right_id)

let neighbors conn note_id =
  match (links conn ~note_id, backlinks conn ~note_id) with
  | Ok outgoing, Ok incoming ->
      Ok
        (outgoing @ incoming
        |> List.map fst
        |> List.sort_uniq String.compare)
  | Error _ as error, _ | _, (Error _ as error) -> error

let neighborhood conn ~note_id ~depth =
  if depth < 0 then Error (Invalid_value "graph neighborhood depth must be non-negative")
  else
    let seen = Hashtbl.create 32 in
    let rec loop distance frontier acc =
      if distance > depth then Ok acc
      else
        let fresh =
          frontier
          |> List.filter (fun id ->
                 if Hashtbl.mem seen id then false
                 else (
                   Hashtbl.add seen id ();
                   true))
        in
        let acc = acc @ List.map (fun id -> (id, distance)) fresh in
        if distance = depth then Ok acc
        else
          List.fold_left
            (fun result id ->
              match result with
              | Error _ as error -> error
              | Ok next -> neighbors conn id |> Result.map (fun ids -> next @ ids))
            (Ok []) fresh
          |> (function
          | Error _ as error -> error
          | Ok next -> loop (distance + 1) next acc)
    in
    loop 0 [ note_id ] [] |> Result.map unique_sorted
