type t = (string, Project.tag list) Hashtbl.t

let empty () = Hashtbl.create 256
let copy = Hashtbl.copy

let keys tags =
  List.map (fun (tag : Project.tag) -> tag.key) tags
  |> List.sort_uniq String.compare

let replace t ~path tags =
  let previous = Hashtbl.find_opt t path |> Option.value ~default:[] in
  Hashtbl.replace t path tags;
  List.sort_uniq String.compare (keys previous @ keys tags)

let remove t ~path =
  let previous = Hashtbl.find_opt t path |> Option.value ~default:[] in
  Hashtbl.remove t path;
  keys previous

let displays t affected_keys =
  let paths =
    Hashtbl.to_seq_keys t |> List.of_seq |> List.sort String.compare
  in
  let display key =
    List.find_map
      (fun path ->
        Hashtbl.find t path
        |> List.find_map (fun (tag : Project.tag) ->
               if String.equal tag.key key then Some tag.display else None))
      paths
  in
  affected_keys |> List.sort_uniq String.compare
  |> List.map (fun key -> (key, display key))
