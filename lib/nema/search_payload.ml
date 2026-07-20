let max_payload_bytes = 32_768
let max_title_bytes = 1_024
let max_breadcrumb_bytes = 1_024

let utf8_prev_boundary text index =
  let rec loop i =
    if i <= 0 then 0
    else
      let byte = Char.code text.[i] in
      if byte land 0xC0 = 0x80 then loop (i - 1) else i
  in
  loop index

let clip_utf8 ~max_bytes text =
  if String.length text <= max_bytes then text
  else if max_bytes <= 3 then String.sub text 0 (utf8_prev_boundary text max_bytes)
  else
    let cut = utf8_prev_boundary text (max_bytes - 3) in
    String.sub text 0 cut ^ "…"

let make_search_text ~title ~breadcrumb ~text =
  let title = clip_utf8 ~max_bytes:max_title_bytes title in
  let breadcrumb = clip_utf8 ~max_bytes:max_breadcrumb_bytes breadcrumb in
  let header =
    if breadcrumb = "" then title ^ "\n\n" else title ^ "\n" ^ breadcrumb ^ "\n\n"
  in
  let header_len = String.length header in
  let remaining = max_payload_bytes - header_len in
  if remaining <= 0 then clip_utf8 ~max_bytes:max_payload_bytes header
  else if String.length text <= remaining then header ^ text
  else header ^ clip_utf8 ~max_bytes:remaining text

let is_block_boundary text index =
  index <= 0
  || index >= String.length text
  || (text.[index] = '\n' && index + 1 < String.length text && text.[index + 1] = '\n')

let find_split text ~budget ~from ~block_boundaries =
  let limit = min (String.length text) (from + budget) in
  if limit >= String.length text then String.length text
  else
    match
      List.fold_left
        (fun best boundary ->
          if boundary > from && boundary <= limit then max best boundary else best)
        0 block_boundaries
    with
    | boundary when boundary > from -> boundary
    | _ ->
        let rec loop i best =
          if i <= from then
            match best with
            | Some index -> index + 2
            | None ->
                let hard = utf8_prev_boundary text limit in
                if hard <= from then limit else hard
          else if is_block_boundary text i then loop (i - 1) (Some i)
          else loop (i - 1) best
        in
        (* A blank-line split consumes both newline bytes, so its first byte must be
           at most [limit - 2]. *)
        loop (limit - 2) None

let header_budget ~title ~breadcrumb =
  let title = clip_utf8 ~max_bytes:max_title_bytes title in
  let breadcrumb = clip_utf8 ~max_bytes:max_breadcrumb_bytes breadcrumb in
  let header =
    if breadcrumb = "" then title ^ "\n\n" else title ^ "\n" ^ breadcrumb ^ "\n\n"
  in
  max 1 (max_payload_bytes - String.length header)

let chunk_section ?(block_boundaries = []) ~section_id ~title ~breadcrumb ~text
    ~byte_start () =
  let budget = header_budget ~title ~breadcrumb in
  if text = "" then
    let search_text = make_search_text ~title ~breadcrumb ~text:"" in
    let id = Ids.search_chunk ~section_id ~byte_start ~byte_end:byte_start in
    [ (id, byte_start, byte_start, "", search_text) ]
  else
    let rec loop offset acc =
      if offset >= String.length text then List.rev acc
      else
        let stop = find_split text ~budget ~from:offset ~block_boundaries in
        let stop = if stop <= offset then min (String.length text) (offset + 1) else stop in
        let chunk_text = String.sub text offset (stop - offset) in
        let abs_start = byte_start + offset in
        let abs_end = byte_start + stop in
        let search_text = make_search_text ~title ~breadcrumb ~text:chunk_text in
        let id =
          Ids.search_chunk ~section_id ~byte_start:abs_start ~byte_end:abs_end
        in
        loop stop ((id, abs_start, abs_end, chunk_text, search_text) :: acc)
    in
    loop 0 []
