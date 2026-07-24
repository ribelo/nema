type job_kind = Sync | Rebuild
type graph_op = Links | Backlinks | Neighborhood of int

type route =
  | Health
  | Search of {
      mode : Search.mode;
      query : string;
      top : int;
      filter : Filter.t option;
    }
  | Accept_job of job_kind
  | Job_status of { kind : job_kind; id : string }
  | Note_show of string
  | Cypher of { query : string; params : Db.Param.t list }
  | Graph_ref of { op : graph_op; ref_ : string }
  | Graph_tagged of string
  | Graph_orphans

val decode :
  Eta_http.Server.Request.t ->
  ((route, Error.t) result, Eta_http.Server.Error.t) Eta.Effect.t
