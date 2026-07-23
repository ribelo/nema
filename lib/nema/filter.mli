type path_op = Path_eq | Path_under
type freshness = Current | Stale
type property_origin = Frontmatter | Inline | Any
type property_op = Exists | Eq of value_type * Output.Json.t
and value_type = Null | String | Number | Boolean | Date

type reference_direction = Outgoing | Incoming

type t

type view =
  | V_all of t list
  | V_any of t list
  | V_not of t
  | V_path of { op : path_op; value : string }
  | V_tag of string
  | V_property of {
      origin : property_origin;
      path : string;
      op : property_op;
    }
  | V_reference of { direction : reference_direction; document_path : string }
  | V_freshness of freshness

val parse : Output.Json.t option -> (t option, string) result
val view : t -> view
val normalize_vault_path : string -> (string, string) result
