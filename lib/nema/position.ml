type t = { start_offset : int; end_offset : int }

let make ~start_offset ~end_offset =
  if start_offset < 0 then Error "start offset must be non-negative"
  else if end_offset < start_offset then
    Error "end offset must be greater than or equal to start offset"
  else Ok { start_offset; end_offset }

let unsafe_make ~start_offset ~end_offset =
  match make ~start_offset ~end_offset with
  | Ok position -> position
  | Error message -> invalid_arg ("Position.unsafe_make: " ^ message)

let start_offset t = t.start_offset
let end_offset t = t.end_offset
let length t = t.end_offset - t.start_offset

let merge left right =
  {
    start_offset = min left.start_offset right.start_offset;
    end_offset = max left.end_offset right.end_offset;
  }
