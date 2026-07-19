type path_op = Path_eq | Path_under
type freshness = Current | Stale
type property_origin = Frontmatter | Inline | Any
type property_op = Exists | Eq of value_type * Output.Json.t
and value_type = Null | String | Number | Boolean | Date

type reference_direction = Outgoing | Incoming

type t =
  | All of t list
  | Any of t list
  | Not of t
  | Path of { op : path_op; value : string }
  | Tag of string
  | Property of {
      origin : property_origin;
      path : string;
      op : property_op;
    }
  | Reference of { direction : reference_direction; document_path : string }
  | Freshness of freshness

val parse : Output.Json.t option -> (t option, string) result
val normalize_vault_path : string -> (string, string) result
