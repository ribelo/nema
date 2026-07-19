let escape_token token =
  token
  |> String.split_on_char '~'
  |> String.concat "~0"
  |> String.split_on_char '/'
  |> String.concat "~1"

let of_tokens tokens =
  match tokens with
  | [] -> ""
  | tokens ->
      tokens |> List.map escape_token |> List.map (fun token -> "/" ^ token)
      |> String.concat ""

let root = ""
