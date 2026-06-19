type provider = {
  model_id : string;
  config_hash : string;
}

type section = {
  section_id : string;
  note_id : string;
  note_title : string;
  section_text : string;
  section_payload : string;
  content_hash : string;
  level : int;
  heading : string;
  byte_start : int;
  embedding_content_hash : Db.Value.t;
  embedding_model_id : Db.Value.t;
  embedding_config_hash : Db.Value.t;
}

let payload ~title ~breadcrumb ~text =
  if String.equal breadcrumb "" then title ^ "\n\n" ^ text
  else title ^ "\n" ^ breadcrumb ^ "\n\n" ^ text

let attach_payloads rows =
  let sorted =
    List.sort
      (fun left right ->
        match String.compare left.note_id right.note_id with
        | 0 -> Int.compare left.byte_start right.byte_start
        | value -> value)
      rows
  in
  let rec run current_note stack acc = function
    | [] -> List.rev acc
    | section :: rest ->
        let stack = if String.equal current_note section.note_id then stack else [] in
        let stack = List.filter (fun parent -> parent.level < section.level) stack in
        let breadcrumb =
          if section.level = 0 || String.equal section.heading "" then ""
          else
            List.rev_map (fun parent -> parent.heading) stack
            @ [ section.heading ]
            |> String.concat " > "
        in
        let section =
          {
            section with
            section_payload =
              payload ~title:section.note_title ~breadcrumb
                ~text:section.section_text;
          }
        in
        let stack = if section.level = 0 then stack else section :: stack in
        run section.note_id stack (section :: acc) rest
  in
  run "" [] [] sorted

let needs_embedding provider section =
  match
    ( section.embedding_content_hash,
      section.embedding_model_id,
      section.embedding_config_hash )
  with
  | Db.Value.String content_hash, Db.Value.String model_id, Db.Value.String config_hash ->
      (not (String.equal content_hash section.content_hash))
      || (not (String.equal model_id provider.model_id))
      || not (String.equal config_hash provider.config_hash)
  | _ -> true

let utf8_char_width byte =
  if byte land 0b1000_0000 = 0 then 1
  else if byte land 0b1110_0000 = 0b1100_0000 then 2
  else if byte land 0b1111_0000 = 0b1110_0000 then 3
  else if byte land 0b1111_1000 = 0b1111_0000 then 4
  else 1

let valid_utf8_prefix_length text max_bytes =
  let limit = min (String.length text) max_bytes in
  let rec codepoint_start index =
    if index <= 0 then 0
    else
      let byte = Char.code text.[index] in
      if byte land 0b1100_0000 = 0b1000_0000 then
        codepoint_start (index - 1)
      else index
  in
  if limit = String.length text then limit
  else
    let start = codepoint_start (limit - 1) in
    let width = utf8_char_width (Char.code text.[start]) in
    if start + width <= limit then limit else start

let truncate_payload ?(max_bytes = 32 * 1024) ~section_id text =
  if max_bytes < 0 then invalid_arg "max_bytes must be non-negative";
  if String.length text <= max_bytes then text
  else (
    let length = valid_utf8_prefix_length text max_bytes in
    Output.Stderr.warn
      (Printf.sprintf "embedding payload truncated for %s by %d bytes" section_id
         (String.length text - length));
    String.sub text 0 length)

let rec take_loop n acc = function
  | [] -> (List.rev acc, [])
  | rest when n = 0 -> (List.rev acc, rest)
  | item :: rest -> take_loop (n - 1) (item :: acc) rest

let take n items = take_loop n [] items

(* Batching is local to embedding queue scheduling for now; keeping it here avoids
   a shared list utility whose only production caller would be this module. *)
let batches size items =
  if size <= 0 then invalid_arg "Indexer.embed_pending: batch_size must be positive";
  let rec loop acc = function
    | [] -> List.rev acc
    | items ->
        let batch, rest = take size items in
        loop (batch :: acc) rest
  in
  loop [] items
