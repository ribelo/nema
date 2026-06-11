type indexed_section = {
  section_id : string;
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
  byte_end : int;
  text : string;
  parent_id : string option;
}

type heading_seed = {
  level : int;
  heading : string;
  heading_id : string;
  byte_start : int;
}

let substring source start stop = String.sub source start (max 0 (stop - start))

let unique_heading_id seen heading =
  let base =
    match Slug.heading heading with
    | "" -> "section"
    | slug -> slug
  in
  let rec loop suffix =
    let candidate =
      if suffix = 1 then base else Printf.sprintf "%s-%d" base suffix
    in
    if Hashtbl.mem seen candidate then loop (suffix + 1)
    else (
      Hashtbl.add seen candidate ();
      candidate)
  in
  loop 1

let rec section_seeds_from_blocks seen blocks =
  List.concat_map
    (fun (block : Ast.block) ->
      match block.value with
      | Heading { level; content } ->
          let heading = Indexer_ast_collect.inline_text content in
          [
            {
              level;
              heading;
              heading_id = unique_heading_id seen heading;
              byte_start = Position.start_offset block.position;
            };
          ]
      | Block_quote blocks -> section_seeds_from_blocks seen blocks
      | Callout { contents; _ } -> section_seeds_from_blocks seen contents
      | List items ->
          List.concat_map
            (fun (item : Ast.list_item) ->
              section_seeds_from_blocks seen item.blocks)
            items
      | _ -> [])
    blocks

let section_seeds blocks =
  let seen = Hashtbl.create 16 in
  section_seeds_from_blocks seen blocks

let build ?(body_start = 0) ~note_id ~source blocks =
  let seeds = section_seeds blocks in
  let body_start =
    match blocks with
    | [] -> body_start
    | block :: _ -> Position.start_offset block.position
  in
  let first_heading_start =
    match seeds with [] -> String.length source | seed :: _ -> seed.byte_start
  in
  let synthetic =
    {
      section_id = note_id ^ "#0";
      level = 0;
      heading = "";
      heading_id = "";
      byte_start = body_start;
      byte_end = first_heading_start;
      text = substring source body_start first_heading_start;
      parent_id = None;
    }
  in
  let rec loop index (stack : indexed_section list) acc = function
    | [] -> List.rev acc
    | seed :: rest ->
        let byte_end =
          match rest with [] -> String.length source | next :: _ -> next.byte_start
        in
        let stack =
          List.filter
            (fun (parent : indexed_section) -> parent.level < seed.level)
            stack
        in
        let parent_id =
          match stack with
          | parent :: _ -> Some parent.section_id
          | [] -> Some synthetic.section_id
        in
        let section =
          {
            section_id = note_id ^ "#" ^ string_of_int index;
            level = seed.level;
            heading = seed.heading;
            heading_id = seed.heading_id;
            byte_start = seed.byte_start;
            byte_end;
            text = substring source seed.byte_start byte_end;
            parent_id;
          }
        in
        loop (index + 1) (section :: stack) (section :: acc) rest
  in
  loop 1 [] [ synthetic ] seeds
