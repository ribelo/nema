val slug : string -> string

type error =
  | Invalid_value of string
  | Json_error of string
  | Io_error of string
  | Parse_error of Parse_error.t
  | Vault_marker_missing of string
  | Note_ref_not_found of string
  | Ambiguous_note_ref of string
  | Note_ref_outside_vault of string
  | Editor_failed of int

val pp_error : Format.formatter -> error -> unit
val show_error : error -> string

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

val parse_frontmatter_flag : string -> (string * frontmatter_value, error) result
val parse_new_json :
  string ->
  (string * string * (string * frontmatter_value) list * string option, error) result
val parse_update_json : string -> ((string * frontmatter_value) list * string option, error) result

val create :
  ?now:float ->
  ?uuid:string ->
  ?editor:string ->
  ?frontmatter:(string * frontmatter_value) list ->
  ?body:string ->
  vault:Vault.t ->
  kind:string ->
  title:string ->
  edit:bool ->
  unit ->
  (string, error) Eta.Effect.t

val resolve_ref : vault:Vault.t -> ref:string -> (string, error) result

val update :
  vault:Vault.t ->
  ref:string ->
  frontmatter:(string * frontmatter_value) list ->
  body:string option ->
  (string, error) result

val to_json : frontmatter_value -> Output.Json.t
val to_db_value : frontmatter_value -> Db.Value.t
val record_to_json : show -> Output.Json.t
val record_to_pretty : show -> string

val show : vault:Vault.t -> ref:string -> (show, error) result
