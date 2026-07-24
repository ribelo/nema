let error_to_string = function
  | Eta_ai.Eta_http_error _ as error ->
      (Eta_ai.project_ai_error error).diagnostic
  | Provider_error { provider; status; code; message; _ } ->
      Printf.sprintf "%s provider error%s%s: %s" provider
        (match status with
        | None -> ""
        | Some status -> " status " ^ string_of_int status)
        (match code with None -> "" | Some code -> " code " ^ code)
        message
  | Decode_error { provider; message; _ } ->
      Printf.sprintf "%s decode error: %s" provider message
  | Invalid_tool { name; message } ->
      Printf.sprintf "invalid tool %s: %s" name message
  | Unsupported { provider; feature } ->
      Printf.sprintf "%s does not support %s" provider feature

let request ~model ~dimensions ~input =
  let open Eta_ai.Embedding in
  {
    model;
    input;
    encoding_format = Some "float";
    dimensions = Some dimensions;
    user = None;
  }
