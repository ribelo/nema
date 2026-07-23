let digest parts =
  let payload =
    parts
    |> List.map (fun part -> string_of_int (String.length part) ^ ":" ^ part)
    |> String.concat ""
  in
  Digest.string payload |> Digest.to_hex

let content_hash source = Digest.string source |> Digest.to_hex

let section ~document_path ~ordinal =
  digest [ "section"; document_path; string_of_int ordinal ]

let block ~document_path ~block_id =
  digest [ "block"; document_path; block_id ]

let property ~document_path ~origin ~path ~ordinal =
  digest
    [ "property"; document_path; origin; path; string_of_int ordinal ]

type reference_origin = Wikilink | Markdown_link | Frontmatter
type reference_kind = Link | Embed | Property_reference
type job_kind = Sync | Rebuild

let reference_origin_to_string = function
  | Wikilink -> "wikilink"
  | Markdown_link -> "markdown_link"
  | Frontmatter -> "frontmatter"

let reference_kind_to_string = function
  | Link -> "link"
  | Embed -> "embed"
  | Property_reference -> "property"

let reference ~document_path ~byte_start ~byte_end ~origin ~property_path
    ~property_ordinal ~kind ~raw_target =
  digest
    [
      "reference";
      document_path;
      string_of_int byte_start;
      string_of_int byte_end;
      reference_origin_to_string origin;
      Option.value property_path ~default:"";
      Option.fold ~none:"" ~some:string_of_int property_ordinal;
      reference_kind_to_string kind;
      raw_target;
    ]

let opaque_content ~document_path ~byte_start ~byte_end =
  digest
    [
      "opaque";
      document_path;
      string_of_int byte_start;
      string_of_int byte_end;
    ]

let search_chunk ~section_id ~byte_start ~byte_end =
  digest
    [
      "search_chunk";
      section_id;
      string_of_int byte_start;
      string_of_int byte_end;
    ]

let embedding_key ~embedding_config_hash ~payload_version ~search_text =
  digest
    [ "embedding"; embedding_config_hash; payload_version; search_text ]

let random_hex bytes =
  let buffer = Bytes.create bytes in
  for i = 0 to bytes - 1 do
    Bytes.set buffer i (Char.chr (Random.int 256))
  done;
  let text = Bytes.unsafe_to_string buffer in
  Digest.string text |> Digest.to_hex

let job ~kind () =
  let now = Printf.sprintf "%.0f" (Unix.gettimeofday () *. 1000.) in
  let kind = match kind with Sync -> "sync" | Rebuild -> "rebuild" in
  kind ^ "-" ^ now ^ "-" ^ String.sub (random_hex 8) 0 8

let instance () =
  let pid = string_of_int (Unix.getpid ()) in
  let now = Printf.sprintf "%.0f" (Unix.gettimeofday () *. 1000.) in
  "nema-" ^ pid ^ "-" ^ now ^ "-" ^ String.sub (random_hex 8) 0 12
