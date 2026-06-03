type t = { position : Position.t; message : string }

let make ~position ~message = { position; message }
let position t = t.position
let message t = t.message

let pp formatter t =
  Format.fprintf formatter "%s at bytes %d..%d" t.message
    (Position.start_offset t.position)
    (Position.end_offset t.position)
