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

let concat_pair_queries conn params queries =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (operation, cypher) :: rest ->
        Result.bind (pair_query conn operation cypher params) (fun rows ->
            loop (List.rev_append rows acc) rest)
  in
  loop [] queries

let unique_pairs pairs =
  List.sort_uniq
    (fun (left_id, left_kind) (right_id, right_kind) ->
      match String.compare left_id right_id with
      | 0 -> String.compare left_kind right_kind
      | cmp -> cmp)
    pairs

let concat_id_queries conn queries =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (operation, cypher) :: rest ->
        Db.Connection.query conn
          (Db.Query.raw ~cypher ~decode:Db.Decode.(string "id") ())
        |> db operation
        |> fun result ->
        Result.bind result (fun ids -> loop (List.rev_append ids acc) rest)
  in
  loop [] queries

let relation_link_queries relation_names =
  List.map
    (fun relation ->
      ( "read " ^ relation ^ " edges",
        "MATCH (:Note {id: $note_id})-[:" ^ relation
        ^ "]->(target:Note) RETURN target.id AS id, '" ^ relation
        ^ "' AS edge_kind" ))
    relation_names

let relation_backlink_queries relation_names =
  List.map
    (fun relation ->
      ( "read " ^ relation ^ " backlinks",
        "MATCH (source:Note)-[:" ^ relation
        ^ "]->(:Note {id: $note_id}) RETURN source.id AS id, '" ^ relation
        ^ "' AS edge_kind" ))
    relation_names

let links conn ~relation_names ~note_id =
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
    @ relation_link_queries relation_names
  in
  concat_pair_queries conn params queries |> Result.map unique_pairs

let backlinks conn ~relation_names ~note_id =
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
    @ relation_backlink_queries relation_names
  in
  concat_pair_queries conn params queries |> Result.map unique_pairs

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
    (Db.Query.raw
       ~cypher:"MATCH (n:Note) WHERE n.state = 'indexed' RETURN n.id AS id"
       ~decode:Db.Decode.(string "id") ())
  |> db "read Note ids"

let edge_note_ids conn ~relation_names =
  let relation_queries =
    relation_names
    |> List.concat_map (fun relation ->
           [
             ( "read outgoing " ^ relation ^ " note ids",
               "MATCH (n:Note)-[:" ^ relation
               ^ "]->(:Note) RETURN n.id AS id" );
             ( "read incoming " ^ relation ^ " note ids",
               "MATCH (:Note)-[:" ^ relation
               ^ "]->(n:Note) RETURN n.id AS id" );
           ])
  in
  let queries =
    [
      ("read outgoing LinksTo note ids", "MATCH (n:Note)-[:LinksTo]->(:Note) RETURN n.id AS id");
      ("read incoming LinksTo note ids", "MATCH (:Note)-[:LinksTo]->(n:Note) RETURN n.id AS id");
      ("read outgoing Embeds note ids", "MATCH (n:Note)-[:Embeds]->(:Note) RETURN n.id AS id");
      ("read incoming Embeds note ids", "MATCH (:Note)-[:Embeds]->(n:Note) RETURN n.id AS id");
      ("read outgoing LinksToSection note ids", "MATCH (n:Note)-[:LinksToSection]->(:Section) RETURN n.id AS id");
      ("read incoming LinksToSection note ids", "MATCH (:Note)-[:LinksToSection]->(s:Section) RETURN s.note_id AS id");
      ("read outgoing LinksToBlock note ids", "MATCH (n:Note)-[:LinksToBlock]->(:Block) RETURN n.id AS id");
      ("read incoming LinksToBlock note ids", "MATCH (:Note)-[:LinksToBlock]->(b:Block) RETURN b.note_id AS id");
    ]
    @ relation_queries
  in
  concat_id_queries conn queries

let orphans conn ~relation_names () =
  match (note_ids conn, edge_note_ids conn ~relation_names) with
  | Error _ as error, _ | _, (Error _ as error) -> error
  | Ok ids, Ok connected ->
      let connected_table = Hashtbl.create (List.length connected) in
      List.iter (fun id -> Hashtbl.replace connected_table id ()) connected;
      ids
      |> List.filter (fun id -> not (Hashtbl.mem connected_table id))
      |> List.sort String.compare
      |> Result.ok

let unique_sorted pairs =
  pairs |> List.sort_uniq (fun (left_id, _) (right_id, _) -> String.compare left_id right_id)

let neighbors conn ~relation_names note_id =
  match (links conn ~relation_names ~note_id, backlinks conn ~relation_names ~note_id) with
  | Ok outgoing, Ok incoming ->
      Ok
        (outgoing @ incoming
        |> List.map fst
        |> List.sort_uniq String.compare)
  | Error _ as error, _ | _, (Error _ as error) -> error

let note_exists conn note_id =
  Db.Connection.query conn
    (Db.Query.raw
       ~cypher:
         "MATCH (n:Note {id: $note_id}) WHERE n.state = 'indexed' RETURN n.id AS id"
       ~params:[ Db.Param.string "note_id" note_id ]
       ~decode:Db.Decode.(string "id")
       ())
  |> db "read graph neighborhood seed note"
  |> Result.map (function [] -> false | _ -> true)

let neighborhood conn ~relation_names ~note_id ~depth =
  if depth < 0 then Error (Invalid_value "graph neighborhood depth must be non-negative")
  else
    match note_exists conn note_id with
    | Error _ as error -> error
    | Ok false -> Ok []
    | Ok true ->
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
            let acc =
              List.rev_append (List.rev_map (fun id -> (id, distance)) fresh) acc
            in
            if distance = depth then Ok acc
            else
              List.fold_left
                (fun result id ->
                  match result with
                  | Error _ as error -> error
                  | Ok next ->
                      neighbors conn ~relation_names id
                      |> Result.map (fun ids -> List.rev_append ids next))
                (Ok []) fresh
              |> (function
              | Error _ as error -> error
              | Ok next -> loop (distance + 1) next acc)
        in
        loop 0 [ note_id ] []
        |> Result.map (fun rows -> unique_sorted (List.rev rows))
