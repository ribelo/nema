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

let hex_of_bytes bytes =
  let digits = "0123456789abcdef" in
  let hex = Bytes.create (Bytes.length bytes * 2) in
  Bytes.iteri
    (fun index byte ->
      let value = Char.code byte in
      Bytes.set hex (index * 2) digits.[value lsr 4];
      Bytes.set hex ((index * 2) + 1) digits.[value land 0xf])
    bytes;
  Bytes.unsafe_to_string hex

let entropy_hex byte_count =
  Eta.Effect.sync_result (fun () ->
      match
        try
          Ok
            (Unix.openfile "/dev/urandom"
               [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0)
        with Unix.Unix_error (error, operation, argument) ->
          Error (Os_error.message error ~operation ~argument)
      with
      | Error _ as error -> error
      | Ok fd ->
          let bytes = Bytes.create byte_count in
          let rec read offset =
            if offset = byte_count then Ok ()
            else
              match Unix.read fd bytes offset (byte_count - offset) with
              | 0 -> Error "read /dev/urandom: unexpected end of file"
              | count -> read (offset + count)
              | exception Unix.Unix_error (error, operation, argument) ->
                  Error (Os_error.message error ~operation ~argument)
          in
          let read_result = read 0 in
          let close_result =
            match Unix.close fd with
            | () -> Ok ()
            | exception Unix.Unix_error (error, operation, argument) ->
                Error (Os_error.message error ~operation ~argument)
          in
          match (read_result, close_result) with
          | Ok (), Ok () -> Ok (hex_of_bytes bytes)
          | Error message, Ok () -> Error message
          | Ok (), Error message -> Error message
          | Error message, Error close_message ->
              Output.Stderr.error
                ("closing entropy source after read failure failed: "
               ^ close_message);
              Error message)
  |> Eta.Effect.named "nema.ids.entropy"

let job ~kind =
  let kind = match kind with Sync -> "sync" | Rebuild -> "rebuild" in
  entropy_hex 16 |> Eta.Effect.map (fun nonce -> kind ^ "-" ^ nonce)

let instance () =
  entropy_hex 16 |> Eta.Effect.map (fun nonce -> "nema-" ^ nonce)
