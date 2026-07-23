let message error ~operation ~argument =
  let cause = Unix.error_message error in
  match (operation, argument) with
  | "", "" -> cause
  | operation, "" -> operation ^ ": " ^ cause
  | "", argument -> argument ^ ": " ^ cause
  | operation, argument -> operation ^ " " ^ argument ^ ": " ^ cause
