type t = {
  mutable status : Health.watcher_status;
  mutable last_event_at : string option;
  mutable last_error : string option;
  file_mtimes : (string, int64) Hashtbl.t;
  mutable watcher : Watcher.t option;
  pending_paths : (string, bool) Hashtbl.t;
  mutable overflow : bool;
  mutable last_event_mono : float option;
  mutable retry_at_mono : float option;
  mutable buffering : bool;
}

let create () =
  {
    status = Health.Watcher_healthy;
    last_event_at = None;
    last_error = None;
    file_mtimes = Hashtbl.create 256;
    watcher = None;
    pending_paths = Hashtbl.create 64;
    overflow = false;
    last_event_mono = None;
    retry_at_mono = None;
    buffering = false;
  }

let status t = t.status
let last_event_at t = t.last_event_at
let last_error t = t.last_error

let mark_healthy t =
  t.status <- Health.Watcher_healthy;
  t.last_error <- None

let mark_degraded t message =
  t.status <- Health.Watcher_degraded;
  t.last_error <- Some message

let replace_mtime t ~path ~mtime = Hashtbl.replace t.file_mtimes path mtime
let remove_mtime t path = Hashtbl.remove t.file_mtimes path

let report_diagnostics t watcher =
  match Watcher.take_diagnostics watcher with
  | [] -> false
  | diagnostics ->
      List.iter Output.Stderr.error diagnostics;
      mark_degraded t (List.hd (List.rev diagnostics));
      true

let start t ~vault_root =
  match t.watcher with
  | Some _ -> Ok ()
  | None -> (
      try
        let watcher = Watcher.start ~vault_root in
        t.watcher <- Some watcher;
        if not (report_diagnostics t watcher) then mark_healthy t;
        Ok ()
      with Unix.Unix_error (error, operation, argument) ->
        let message =
          "inotify unavailable: " ^ Os_error.message error ~operation ~argument
        in
        mark_degraded t message;
        Error message)

let close t =
  match t.watcher with
  | None -> ()
  | Some watcher ->
      Watcher.close watcher;
      t.watcher <- None

let fd t = Option.map Watcher.fd t.watcher
let is_started t = Option.is_some t.watcher

let is_obsidian_path path =
  path |> String.split_on_char '/'
  |> List.exists (String.equal ".obsidian")

let mark_activity t ~now_unix ~now_mono =
  t.last_event_at <- Some (Time_util.to_rfc3339 now_unix);
  t.last_event_mono <- Some now_mono

let observe t ~now_unix ~now_mono (event : Watcher.event) =
  match event.kind with
  | Watcher.Overflow ->
      mark_activity t ~now_unix ~now_mono;
      t.overflow <- true;
      t.retry_at_mono <- None;
      mark_degraded t "inotify queue overflow; running authoritative rescan"
  | _ -> (
      match event.vault_path with
      | None -> ()
      | Some path ->
          if
            not (is_obsidian_path path)
            && (path = "" || String.ends_with ~suffix:".md" path
               || not (String.contains path '.'))
          then (
            Hashtbl.replace t.pending_paths path (event.kind = Watcher.Deleted);
            mark_activity t ~now_unix ~now_mono))

let drain t ~now_unix ~now_mono =
  match t.watcher with
  | None -> []
  | Some watcher -> (
      match Watcher.poll watcher with
      | events ->
          ignore (report_diagnostics t watcher);
          List.iter (observe t ~now_unix ~now_mono) events;
          events
      | exception Unix.Unix_error (error, operation, path) ->
          let message =
            Printf.sprintf "watcher read failed: %s (%s %s)"
              (Unix.error_message error) operation path
          in
          Output.Stderr.error message;
          mark_degraded t message;
          close t;
          t.overflow <- true;
          mark_activity t ~now_unix ~now_mono;
          [])

let buffering t = t.buffering
let set_buffering t buffering = t.buffering <- buffering
let overflow t = t.overflow
let set_overflow t overflow = t.overflow <- overflow
let pending_count t = Hashtbl.length t.pending_paths
let clear_pending t = Hashtbl.clear t.pending_paths

let take_pending t =
  let paths =
    Hashtbl.fold
      (fun path force_delete acc -> (path, force_delete) :: acc)
      t.pending_paths []
  in
  Hashtbl.clear t.pending_paths;
  paths

let last_event_mono t = t.last_event_mono
let clear_last_event_mono t = t.last_event_mono <- None
let retry_at_mono t = t.retry_at_mono
let schedule_retry t ~now_mono = t.retry_at_mono <- Some (now_mono +. 1.)
let clear_retry t = t.retry_at_mono <- None
