type event_kind = Modified | Created | Deleted | Moved | Overflow

type event = {
  vault_path : string option;
  kind : event_kind;
}

type t = {
  fd : Unix.file_descr;
  vault_root : string;
  root_real : string;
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

let is_markdown name =
  Filename.check_suffix name ".md"

let join_vault parent name =
  if parent = "" then name else parent ^ "/" ^ name

let abs_join dir name = Filename.concat dir name

let should_skip_name name =
  name = "" || name = "." || name = ".." || name = ".obsidian"

let starts_with ~prefix value =
  let plen = String.length prefix in
  String.length value >= plen && String.sub value 0 plen = prefix

let under_root ~root candidate =
  let prefix =
    if String.ends_with ~suffix:Filename.dir_sep root then root
    else root ^ Filename.dir_sep
  in
  String.equal candidate root || starts_with ~prefix candidate

let supported_symlink_target t ~logical_root_real target_real =
  not
    (under_root ~root:t.root_real target_real
    || under_root ~root:target_real t.root_real
    || under_root ~root:target_real logical_root_real)

let unregister_abs t absolute =
  match Hashtbl.find_opt t.real_by_abs absolute with
  | None -> ()
  | Some real ->
      Hashtbl.remove t.real_by_abs absolute;
      Hashtbl.remove t.by_real real

let rec add_dir_tree t ~absolute ~vault_prefix ~logical_root_real ~found =
  match Unix.realpath absolute with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
  | real ->
      add_real_dir_tree t ~absolute ~vault_prefix ~logical_root_real ~found ~real

and add_real_dir_tree t ~absolute ~vault_prefix ~logical_root_real ~found ~real =
  let should_scan =
    match Hashtbl.find_opt t.by_real real with
    | Some watched ->
        if not (String.equal watched absolute) then
          diagnostic t ~vault_path:vault_prefix
            "directory target is already reachable through another Vault path";
        String.equal watched absolute
    | None ->
        let wd =
          match Inotify.add_watch t.fd absolute ~mask:Inotify.mask_watch with
          | exception Unix.Unix_error
              ((Unix.ENOENT | Unix.ENOTDIR), _, _)
            when not (String.equal absolute t.vault_root) ->
              None
          | exception Unix.Unix_error (err, _, _) ->
              raise (Unix.Unix_error (err, "inotify_add_watch", absolute))
          | wd -> Some wd
        in
        (match wd with
        | None -> false
        | Some wd ->
            Hashtbl.replace t.by_wd wd absolute;
            Hashtbl.replace t.by_abs absolute wd;
            Hashtbl.replace t.by_real real absolute;
            Hashtbl.replace t.real_by_abs absolute real;
            true)
  in
  if should_scan then
    match Unix.opendir absolute with
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
    | exception Unix.Unix_error (err, fn, arg) ->
        raise (Unix.Unix_error (err, fn, arg))
    | dir ->
        Fun.protect
          ~finally:(fun () -> Unix.closedir dir)
          (fun () ->
            let rec loop () =
              match Unix.readdir dir with
              | exception End_of_file -> ()
              | name when should_skip_name name -> loop ()
              | name ->
                  let child_abs = abs_join absolute name in
                  let child_vault = join_vault vault_prefix name in
                  (match Unix.lstat child_abs with
                  | exception Unix.Unix_error
                      ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                      ()
                  | exception Unix.Unix_error (err, fn, arg) ->
                      raise (Unix.Unix_error (err, fn, arg))
                  | { st_kind = S_DIR; _ } ->
                      add_dir_tree t ~absolute:child_abs
                        ~vault_prefix:child_vault ~logical_root_real ~found
                  | { st_kind = S_LNK; _ } -> (
                      match Unix.stat child_abs with
                      | exception Unix.Unix_error _ -> ()
                      | { st_kind = S_DIR; _ } ->
                          (match Unix.realpath child_abs with
                          | exception Unix.Unix_error
                              ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                              ()
                          | target_real ->
                              if
                                supported_symlink_target t ~logical_root_real
                                  target_real
                              then
                                add_dir_tree t ~absolute:child_abs
                                  ~vault_prefix:child_vault
                                  ~logical_root_real:target_real ~found
                              else
                                diagnostic t ~vault_path:child_vault
                                  "unsupported directory symlink target (inside, parent, or already reachable)")
                      | _ -> ())
                  | { st_kind = S_REG; _ } when is_markdown name ->
                      let is_new =
                        not (Hashtbl.mem t.known_files child_vault)
                      in
                      Hashtbl.replace t.known_files child_vault ();
                      if is_new then found := child_vault :: !found
                  | _ -> ());
                  loop ()
            in
            loop ())

let start ~vault_root =
  let root =
    if Filename.is_relative vault_root then
      Filename.concat (Sys.getcwd ()) vault_root
    else vault_root
  in
  let root_real = Unix.realpath root in
  let fd = Inotify.init ~nonblock:true in
  let t =
    {
      fd;
      vault_root = root;
      root_real;
      by_wd = Hashtbl.create 64;
      by_abs = Hashtbl.create 64;
      by_real = Hashtbl.create 64;
      real_by_abs = Hashtbl.create 64;
      known_files = Hashtbl.create 256;
      diagnostics = [];
    }
  in
  (try
     add_dir_tree t ~absolute:root ~vault_prefix:""
       ~logical_root_real:root_real ~found:(ref [])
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
  let logical_root_real =
    match Unix.lstat absolute_dir with
    | { st_kind = S_LNK; _ } ->
        let target_real = Unix.realpath absolute_dir in
        if
          supported_symlink_target t ~logical_root_real:t.root_real target_real
        then Some target_real
        else (
          diagnostic t ~vault_path:vault_prefix
            "unsupported directory symlink target (inside, parent, or already reachable)";
          None)
    | _ -> Some t.root_real
  in
  match logical_root_real with
  | None -> []
  | Some logical_root_real ->
      let found = ref [] in
      add_dir_tree t ~absolute:absolute_dir ~vault_prefix ~logical_root_real
        ~found;
      List.rev !found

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
