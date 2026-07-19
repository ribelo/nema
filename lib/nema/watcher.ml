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
}

let is_markdown name =
  Filename.check_suffix name ".md"

let join_vault parent name =
  if parent = "" then name else parent ^ "/" ^ name

let abs_join dir name = Filename.concat dir name

let should_skip_name name =
  name = "" || name = "." || name = ".." || name = ".obsidian"

let rec add_dir_tree t ~absolute ~vault_prefix =
  if Hashtbl.mem t.by_abs absolute then ()
  else
    match Inotify.add_watch t.fd absolute ~mask:Inotify.mask_watch with
    | exception Unix.Unix_error (err, _, _) ->
        (* Propagate root failure; ignore nested failures after root is armed. *)
        if absolute = t.vault_root then
          raise (Unix.Unix_error (err, "inotify_add_watch", absolute))
    | wd ->
        Hashtbl.replace t.by_wd wd absolute;
        Hashtbl.replace t.by_abs absolute wd;
        match Unix.opendir absolute with
        | exception Unix.Unix_error _ -> ()
        | dir ->
            Fun.protect
              ~finally:(fun () -> Unix.closedir dir)
              (fun () ->
                let rec loop () =
                  match Unix.readdir dir with
                  | exception End_of_file -> ()
                  | name when should_skip_name name -> loop ()
                  | name -> (
                      let child_abs = abs_join absolute name in
                      let child_vault = join_vault vault_prefix name in
                      match Unix.lstat child_abs with
                      | exception Unix.Unix_error _ -> loop ()
                      | { st_kind = S_DIR; _ } ->
                          add_dir_tree t ~absolute:child_abs
                            ~vault_prefix:child_vault;
                          loop ()
                      | { st_kind = S_LNK; _ } -> (
                          match Unix.stat child_abs with
                          | exception Unix.Unix_error _ -> loop ()
                          | { st_kind = S_DIR; _ } ->
                              (* Supported disjoint mount: watch target under
                                 the symlink's vault prefix. *)
                              add_dir_tree t ~absolute:child_abs
                                ~vault_prefix:child_vault;
                              loop ()
                          | _ -> loop ())
                      | _ -> loop ())
                in
                loop ())

let start ~vault_root =
  let root =
    if Filename.is_relative vault_root then
      Filename.concat (Sys.getcwd ()) vault_root
    else vault_root
  in
  let fd = Inotify.init ~nonblock:true in
  let t =
    {
      fd;
      vault_root = root;
      by_wd = Hashtbl.create 64;
      by_abs = Hashtbl.create 64;
    }
  in
  (try add_dir_tree t ~absolute:root ~vault_prefix:"" with
  | exn ->
      (try Unix.close fd with _ -> ());
      raise exn);
  if Hashtbl.length t.by_wd = 0 then (
    (try Unix.close fd with _ -> ());
    raise
      (Unix.Unix_error (Unix.ENOSPC, "inotify_add_watch", root)));
  t

let fd t = t.fd

let note_directory t ~absolute_dir ~vault_prefix =
  add_dir_tree t ~absolute:absolute_dir ~vault_prefix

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
            Hashtbl.remove t.by_abs abs)
      else
        let kind = kind_of_mask mask in
        let path_opt = vault_path_of t ~wd ~name in
        (match (kind, path_opt, is_dir_mask mask) with
        | Created, Some vpath, true ->
            let abs =
              if vpath = "" then t.vault_root
              else Filename.concat t.vault_root vpath
            in
            note_directory t ~absolute_dir:abs ~vault_prefix:vpath
        | _ -> ());
        match path_opt with
        | None -> ()
        | Some vpath ->
            let interesting =
              vpath = ""
              || is_markdown (Filename.basename vpath)
              || is_dir_mask mask
              || kind = Deleted || kind = Moved || kind = Created
            in
            if interesting && not (String.starts_with ~prefix:".obsidian" vpath)
            then events := { vault_path = Some vpath; kind } :: !events)
    raw;
  List.rev !events

let close t =
  Hashtbl.iter (fun wd _ -> try Inotify.rm_watch t.fd wd with _ -> ()) t.by_wd;
  Hashtbl.clear t.by_wd;
  Hashtbl.clear t.by_abs;
  try Unix.close t.fd with _ -> ()
