val slug : string -> string

val create :
  ?now:float ->
  ?uuid:string ->
  ?editor:string ->
  vault:Vault.t ->
  title:string ->
  template:string option ->
  edit:bool ->
  unit ->
  (string, string) result
