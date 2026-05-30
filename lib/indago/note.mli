val slug : string -> string

type frontmatter_value =
  | Null
  | Bool of bool
  | Number of string
  | Bare of string
  | String of string
  | List of frontmatter_value list
  | Object of (string * frontmatter_value) list

type show = {
  path : string;
  frontmatter : (string * frontmatter_value) list;
  body : string;
}

val parse_frontmatter_flag : string -> (string * frontmatter_value, string) result
val parse_new_json : string -> (string * (string * frontmatter_value) list * string option, string) result
val parse_update_json : string -> ((string * frontmatter_value) list * string option, string) result

val create :
  ?now:float ->
  ?uuid:string ->
  ?editor:string ->
  ?frontmatter:(string * frontmatter_value) list ->
  ?body:string ->
  vault:Vault.t ->
  title:string ->
  template:string option ->
  edit:bool ->
  unit ->
  (string, string) result

val resolve_ref : vault:Vault.t -> ref:string -> (string, string) result

val update :
  vault:Vault.t ->
  ref:string ->
  frontmatter:(string * frontmatter_value) list ->
  body:string option ->
  (string, string) result

val to_json : frontmatter_value -> Output.Json.t
val to_db_value : frontmatter_value -> Db.Value.t
val record_to_json : show -> Output.Json.t
val record_to_pretty : show -> string

val show : vault:Vault.t -> ref:string -> (show, string) result
