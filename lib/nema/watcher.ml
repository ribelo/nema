type event_kind = Modified | Created | Deleted | Moved | Overflow

type event = {
  vault_path : string option;
  kind : event_kind;
}

type t = {
  fd : Unix.file_descr;
  vault_root : string;
  (** wd -> absolute directory path *)
  by_wd : (int, string) Hashtbl.t;
  (** absolute directory path -> wd *)
  by_abs : (string, int) Hashtbl.t;
  (** canonical directory path -> lexical watched path *)
  by_real : (string, string) Hashtbl.t;
  (** lexical watched path -> canonical directory path *)
  real_by_abs : (string, string) Hashtbl.t;
  (** Vault-relative Markdown paths observed while establishing watches. *)
  known_files : (string, unit) Hashtbl.t;
  mutable diagnostics : string list;
}

let diagnostic t ~vault_path message =
  t.diagnostics <- (vault_path ^ ": " ^ message) :: t.diagnostics

let report_cleanup_error operation = function
  | Unix.Unix_error (error, function_, argument) ->
      Output.Stderr.error
        (Printf.sprintf "%s failed: %s (%s %s)" operation
           (Unix.error_message error) function_ argument)
  | exn -> Output.Stderr.error (operation ^ " failed: " ^ Printexc.to_string exn)

let is_markdown name = Filename.check_suffix name ".md"

let unregister_abs t absolute =
  match Hashtbl.find_opt t.real_by_abs absolute with
  | None -> ()
  | Some real ->
      Hashtbl.remove t.real_by_abs absolute;
      Hashtbl.remove t.by_real real

let start ~vault_root =
  let root =
    if Filename.is_relative vault_root then
      Filename.concat (Sys.getcwd ()) vault_root
    else vault_root
  in
  ignore (Unix.realpath root);
  let fd = Inotify.init ~nonblock:true in
  let t =
    {
      fd;
      vault_root = root;
      by_wd = Hashtbl.create 64;
      by_abs = Hashtbl.create 64;
      by_real = Hashtbl.create 64;
      real_by_abs = Hashtbl.create 64;
      known_files = Hashtbl.create 256;
      diagnostics = [];
    }
  in
  (try
     let on_directory ~vault_path:_ ~absolute_path ~real_path =
       let wd =
         match Inotify.add_watch t.fd absolute_path ~mask:Inotify.mask_watch with
         | exception Unix.Unix_error (err, _, _) ->
             raise (Unix.Unix_error (err, "inotify_add_watch", absolute_path))
         | wd -> wd
       in
       Hashtbl.replace t.by_wd wd absolute_path;
       Hashtbl.replace t.by_abs absolute_path wd;
       Hashtbl.replace t.by_real real_path absolute_path;
       Hashtbl.replace t.real_by_abs absolute_path real_path;
       true
     in
     match Vault.walk_with_directories (Vault.make root) ~on_directory with
     | Error error -> raise (Sys_error (Vault.show_error error))
     | Ok (files, diagnostics) ->
         List.iter
           (fun (file : Vault.file) ->
             Hashtbl.replace t.known_files file.vault_path ())
           files;
         List.iter
           (function
             | Vault.Symlink_excluded { path; reason } ->
                 diagnostic t ~vault_path:path reason
             | error -> diagnostic t ~vault_path:"" (Vault.show_error error))
           diagnostics
   with
  | exn ->
      (try Unix.close fd with exn -> report_cleanup_error "closing failed watcher" exn);
      raise exn);
  if Hashtbl.length t.by_wd = 0 then (
    (try Unix.close fd with exn -> report_cleanup_error "closing empty watcher" exn);
    raise
      (Unix.Unix_error (Unix.ENOSPC, "inotify_add_watch", root)));
  t

let fd t = t.fd

let take_diagnostics t =
  let diagnostics = List.rev t.diagnostics in
  t.diagnostics <- [];
  diagnostics

let note_directory t ~absolute_dir ~vault_prefix =
  let on_directory ~vault_path ~absolute_path ~real_path =
    match Hashtbl.find_opt t.by_real real_path with
    | Some watched ->
        if not (String.equal watched absolute_path) then
          diagnostic t ~vault_path
            "directory target is already reachable through another Vault path";
        false
    | None -> (
        match Inotify.add_watch t.fd absolute_path ~mask:Inotify.mask_watch with
        | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
            diagnostic t ~vault_path
              "directory disappeared while establishing its watch";
            false
        | exception Unix.Unix_error (err, _, _) ->
            raise (Unix.Unix_error (err, "inotify_add_watch", absolute_path))
        | wd ->
            Hashtbl.replace t.by_wd wd absolute_path;
            Hashtbl.replace t.by_abs absolute_path wd;
            Hashtbl.replace t.by_real real_path absolute_path;
            Hashtbl.replace t.real_by_abs absolute_path real_path;
            true)
  in
  match
    Vault.walk_with_directories ~absolute_path:absolute_dir
      ~vault_path:vault_prefix (Vault.make t.vault_root) ~on_directory
  with
  | Error error ->
      diagnostic t ~vault_path:vault_prefix (Vault.show_error error);
      []
  | Ok (files, diagnostics) ->
      List.iter
        (function
          | Vault.Symlink_excluded { path; reason } ->
              diagnostic t ~vault_path:path reason
          | error -> diagnostic t ~vault_path:vault_prefix (Vault.show_error error))
        diagnostics;
      List.filter_map
        (fun (file : Vault.file) ->
          if Hashtbl.mem t.known_files file.vault_path then None
          else (
            Hashtbl.add t.known_files file.vault_path ();
            Some file.vault_path))
        files

let under_directory ~directory path =
  directory = "" || String.equal path directory
  || String.starts_with ~prefix:(directory ^ "/") path

let forget_directory t ~absolute_dir ~vault_prefix =
  let watched =
    Hashtbl.fold
      (fun absolute wd acc ->
        if
          String.equal absolute absolute_dir
          || String.starts_with ~prefix:(absolute_dir ^ Filename.dir_sep) absolute
        then (absolute, wd) :: acc
        else acc)
      t.by_abs []
  in
  List.iter
    (fun (absolute, wd) ->
      Hashtbl.remove t.by_abs absolute;
      Hashtbl.remove t.by_wd wd;
      unregister_abs t absolute;
      try Inotify.rm_watch t.fd wd
      with exn -> report_cleanup_error "removing forgotten inotify watch" exn)
    watched;
  let files =
    Hashtbl.fold
      (fun path () acc ->
        if under_directory ~directory:vault_prefix path then path :: acc else acc)
      t.known_files []
  in
  List.iter (Hashtbl.remove t.known_files) files;
  files

let vault_path_of t ~wd ~name =
  match Hashtbl.find_opt t.by_wd wd with
  | None -> None
  | Some abs_dir ->
      let abs =
        if name = "" then abs_dir else Filename.concat abs_dir name
      in
      let root = t.vault_root in
      let root_pref =
        if String.ends_with ~suffix:Filename.dir_sep root then root
        else root ^ Filename.dir_sep
      in
      if abs = root then Some ""
      else if String.starts_with ~prefix:root_pref abs then
        Some
          (String.sub abs (String.length root_pref)
             (String.length abs - String.length root_pref)
          |> String.split_on_char '\\'
          |> String.concat "/")
      else None

let kind_of_mask mask =
  let open Int32 in
  if logand mask Inotify.mask_overflow <> 0l then Overflow
  else if logand mask Inotify.mask_delete <> 0l then Deleted
  else if logand mask Inotify.mask_move <> 0l then Moved
  else if logand mask Inotify.mask_create <> 0l then Created
  else Modified

let is_dir_mask mask =
  Int32.logand mask Inotify.mask_isdir <> 0l

let is_obsidian_path path =
  path |> String.split_on_char '/'
  |> List.exists (String.equal ".obsidian")

let existing_directory path =
  match Unix.stat path with
  | exception Unix.Unix_error _ -> false
  | { Unix.st_kind = S_DIR; _ } -> true
  | _ -> false

let watch_target_changed t absolute =
  match Hashtbl.find_opt t.real_by_abs absolute with
  | None -> false
  | Some previous -> (
      match Unix.realpath absolute with
      | current -> not (String.equal previous current)
      | exception Unix.Unix_error _ -> true)

let poll t =
  let raw = Inotify.read_events t.fd in
  let events = ref [] in
  List.iter
    (fun (wd, mask, _cookie, name) ->
      if Int32.logand mask Inotify.mask_overflow <> 0l then
        events := { vault_path = None; kind = Overflow } :: !events
      else if Int32.logand mask Inotify.mask_ignored <> 0l then (
        match Hashtbl.find_opt t.by_wd wd with
        | None -> ()
        | Some abs ->
            Hashtbl.remove t.by_wd wd;
            Hashtbl.remove t.by_abs abs;
            unregister_abs t abs)
      else
        let kind = kind_of_mask mask in
        let path_opt = vault_path_of t ~wd ~name in
        let is_dir =
          is_dir_mask mask
          ||
          match path_opt with
          | None -> false
          | Some vpath ->
              let abs =
                if vpath = "" then t.vault_root
                else Filename.concat t.vault_root vpath
              in
              Hashtbl.mem t.by_abs abs
              ||
              match kind with
              | Created | Moved -> existing_directory abs
              | Modified | Deleted | Overflow -> false
        in
        (match (kind, path_opt, is_dir) with
        | (Created | Moved), Some vpath, true
          when not (is_obsidian_path vpath) ->
            let abs =
              if vpath = "" then t.vault_root
              else Filename.concat t.vault_root vpath
            in
            if existing_directory abs then
              (try
                 let removed =
                   if watch_target_changed t abs then
                     forget_directory t ~absolute_dir:abs ~vault_prefix:vpath
                   else []
                 in
                 List.iter
                   (fun path ->
                     events :=
                       { vault_path = Some path; kind = Deleted } :: !events)
                   removed;
                 let discovered =
                   note_directory t ~absolute_dir:abs ~vault_prefix:vpath
                 in
                 List.iter
                   (fun path ->
                     events := { vault_path = Some path; kind } :: !events)
                   discovered
               with Unix.Unix_error _ ->
                 events := { vault_path = None; kind = Overflow } :: !events)
            else
              let removed =
                forget_directory t ~absolute_dir:abs ~vault_prefix:vpath
              in
              List.iter
                (fun path ->
                  events :=
                    { vault_path = Some path; kind = Deleted } :: !events)
                removed
        | Deleted, Some vpath, true when not (is_obsidian_path vpath) ->
            let abs =
              if vpath = "" then t.vault_root
              else Filename.concat t.vault_root vpath
            in
            let removed =
              forget_directory t ~absolute_dir:abs ~vault_prefix:vpath
            in
            List.iter
              (fun path ->
                events := { vault_path = Some path; kind = Deleted } :: !events)
              removed
        | _ -> ());
        match path_opt with
        | None -> ()
        | Some vpath when is_obsidian_path vpath -> ()
        | Some vpath ->
            let markdown = is_markdown (Filename.basename vpath) in
            if markdown && not is_dir then
              let absolute = Filename.concat t.vault_root vpath in
              (match kind with
              | Deleted ->
                  Hashtbl.remove t.known_files vpath;
                  events := { vault_path = Some vpath; kind } :: !events
              | Created | Modified | Moved -> (
                  let remove_nonregular () =
                    if Hashtbl.mem t.known_files vpath then
                      events :=
                        { vault_path = Some vpath; kind = Deleted } :: !events;
                    Hashtbl.remove t.known_files vpath
                  in
                  match Unix.lstat absolute with
                  | exception Unix.Unix_error _ -> remove_nonregular ()
                  | { Unix.st_kind = S_REG; _ } ->
                      Hashtbl.replace t.known_files vpath ();
                      events := { vault_path = Some vpath; kind } :: !events
                  | _ -> remove_nonregular ())
              | Overflow -> ())
            else
              let interesting =
                vpath = "" || is_dir || kind = Deleted || kind = Moved
                || kind = Created
              in
              if interesting then
                events := { vault_path = Some vpath; kind } :: !events)
    raw;
  List.rev !events

let close t =
  Hashtbl.iter
    (fun wd _ ->
      try Inotify.rm_watch t.fd wd
      with exn -> report_cleanup_error "removing inotify watch" exn)
    t.by_wd;
  Hashtbl.clear t.by_wd;
  Hashtbl.clear t.by_abs;
  Hashtbl.clear t.by_real;
  Hashtbl.clear t.real_by_abs;
  try Unix.close t.fd
  with exn -> report_cleanup_error "closing inotify descriptor" exn
