let skip_if_no_inotify () =
  try
    let fd = Nema__Inotify.init ~nonblock:true in
    let dir = Filename.temp_file "nema-w" "" in
    Sys.remove dir;
    Unix.mkdir dir 0o755;
    (try ignore (Nema__Inotify.add_watch fd dir ~mask:Nema__Inotify.mask_watch)
     with Unix.Unix_error (Unix.ENOSPC, _, _) ->
       Unix.close fd;
       Alcotest.skip ());
    Unix.close fd
  with Unix.Unix_error (Unix.ENOSPC, _, _) -> Alcotest.skip ()

let test_raw_inotify () =
  skip_if_no_inotify ();
  let dir = Filename.temp_file "nema-w" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let fd = Nema__Inotify.init ~nonblock:true in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      let wd = Nema__Inotify.add_watch fd dir ~mask:Nema__Inotify.mask_watch in
      Alcotest.(check bool) "wd ok" true (wd >= 0);
      let path = Filename.concat dir "x.md" in
      Out_channel.with_open_bin path (fun oc -> output_string oc "# x\n");
      Unix.sleepf 0.2;
      let rec drain acc n =
        if n <= 0 then acc
        else
          match Nema__Inotify.read_events fd with
          | [] ->
              Unix.sleepf 0.05;
              drain acc (n - 1)
          | evs -> drain (acc @ evs) (n - 1)
      in
      let evs = drain [] 20 in
      Alcotest.(check bool) "raw events" true (evs <> []))

let test_watcher_create () =
  skip_if_no_inotify ();
  let dir = Filename.temp_file "nema-w2" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let w = Nema.Watcher.start ~vault_root:dir in
  Fun.protect
    ~finally:(fun () -> Nema.Watcher.close w)
    (fun () ->
      let path = Filename.concat dir "x.md" in
      Out_channel.with_open_bin path (fun oc ->
          output_string oc "# x\n\nhello\n");
      Unix.sleepf 0.2;
      let rec drain acc n =
        if n <= 0 then acc
        else
          match Nema.Watcher.poll w with
          | [] ->
              Unix.sleepf 0.05;
              drain acc (n - 1)
          | evs -> drain (acc @ evs) (n - 1)
      in
      let evs = drain [] 20 in
      Alcotest.(check bool) "watcher events" true (evs <> []))

let test_watcher_populated_directory_move () =
  skip_if_no_inotify ();
  let root = Filename.temp_file "nema-w-root" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let outside = Filename.temp_file "nema-w-out" "" in
  Sys.remove outside;
  Unix.mkdir outside 0o755;
  let incoming = Filename.concat outside "incoming" in
  let nested = Filename.concat incoming "nested" in
  Unix.mkdir incoming 0o755;
  Unix.mkdir nested 0o755;
  let note = Filename.concat nested "note.md" in
  Out_channel.with_open_bin note (fun oc -> output_string oc "# moved\n");
  let w = Nema.Watcher.start ~vault_root:root in
  Fun.protect
    ~finally:(fun () -> Nema.Watcher.close w)
    (fun () ->
      let rec drain acc n =
        if n <= 0 then acc
        else
          match Nema.Watcher.poll w with
          | [] ->
              Unix.sleepf 0.05;
              drain acc (n - 1)
          | events -> drain (acc @ events) (n - 1)
      in
      let has_note events =
        List.exists
          (fun (event : Nema.Watcher.event) ->
            event.vault_path = Some "incoming/nested/note.md")
          events
      in
      let inside = Filename.concat root "incoming" in
      Unix.rename incoming inside;
      let moved_in = drain [] 20 in
      Alcotest.(check bool)
        "populated move emits descendant" true (has_note moved_in);
      Out_channel.with_open_bin
        (Filename.concat inside "nested/note.md")
        (fun oc -> output_string oc "# changed\n");
      let modified = drain [] 20 in
      Alcotest.(check bool)
        "moved tree remains recursively watched" true (has_note modified);
      Unix.rename inside (Filename.concat outside "moved-out");
      let moved_out = drain [] 20 in
      Alcotest.(check bool)
        "move out emits removed descendant" true (has_note moved_out))

let test_watcher_directory_symlink_lifecycle () =
  skip_if_no_inotify ();
  let root = Filename.temp_file "nema-w-sym-root" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let target = Filename.temp_file "nema-w-sym-target" "" in
  Sys.remove target;
  Unix.mkdir target 0o755;
  let note = Filename.concat target "note.md" in
  Out_channel.with_open_bin note (fun oc -> output_string oc "# linked\n");
  let w = Nema.Watcher.start ~vault_root:root in
  Fun.protect
    ~finally:(fun () -> Nema.Watcher.close w)
    (fun () ->
      let rec drain acc n =
        if n <= 0 then acc
        else
          match Nema.Watcher.poll w with
          | [] ->
              Unix.sleepf 0.05;
              drain acc (n - 1)
          | events -> drain (acc @ events) (n - 1)
      in
      let has_linked_note events =
        List.exists
          (fun (event : Nema.Watcher.event) ->
            event.vault_path = Some "linked/note.md")
          events
      in
      let link = Filename.concat root "linked" in
      Unix.symlink target link;
      Alcotest.(check bool)
        "symlink creation discovers note" true
        (has_linked_note (drain [] 20));
      Out_channel.with_open_bin note (fun oc -> output_string oc "# changed\n");
      Alcotest.(check bool)
        "symlink target remains watched" true
        (has_linked_note (drain [] 20));
      Unix.unlink link;
      Alcotest.(check bool)
        "symlink removal emits note removal" true
        (has_linked_note (drain [] 20)))

let test_watcher_excludes_internal_directory_symlink () =
  skip_if_no_inotify ();
  let root = Filename.temp_file "nema-w-internal" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let notes = Filename.concat root "notes" in
  Unix.mkdir notes 0o755;
  let note = Filename.concat notes "note.md" in
  Out_channel.with_open_bin note (fun oc -> output_string oc "# original\n");
  Unix.symlink notes (Filename.concat root "duplicate");
  let w = Nema.Watcher.start ~vault_root:root in
  Fun.protect
    ~finally:(fun () -> Nema.Watcher.close w)
    (fun () ->
      Alcotest.(check bool)
        "internal symlink diagnostic" true
        (Nema.Watcher.take_diagnostics w <> []);
      Out_channel.with_open_bin note (fun oc -> output_string oc "# changed\n");
      Unix.sleepf 0.2;
      let events = Nema.Watcher.poll w in
      Alcotest.(check bool)
        "original path watched" true
        (List.exists
           (fun (event : Nema.Watcher.event) ->
             event.vault_path = Some "notes/note.md")
           events);
      Alcotest.(check bool)
        "duplicate path not watched" false
        (List.exists
           (fun (event : Nema.Watcher.event) ->
             event.vault_path = Some "duplicate/note.md")
           events))

let test_watcher_directory_symlink_retarget () =
  skip_if_no_inotify ();
  let root = Filename.temp_file "nema-w-retarget-root" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let target_a = Filename.temp_file "nema-w-target-a" "" in
  Sys.remove target_a;
  Unix.mkdir target_a 0o755;
  let target_b = Filename.temp_file "nema-w-target-b" "" in
  Sys.remove target_b;
  Unix.mkdir target_b 0o755;
  Out_channel.with_open_bin (Filename.concat target_a "old.md") (fun oc ->
      output_string oc "# old\n");
  Out_channel.with_open_bin (Filename.concat target_a "same.md") (fun oc ->
      output_string oc "# old same\n");
  Out_channel.with_open_bin (Filename.concat target_b "same.md") (fun oc ->
      output_string oc "# new same\n");
  Out_channel.with_open_bin (Filename.concat target_b "new.md") (fun oc ->
      output_string oc "# new\n");
  let internal = Filename.concat root "internal" in
  Unix.mkdir internal 0o755;
  Out_channel.with_open_bin (Filename.concat internal "internal.md") (fun oc ->
      output_string oc "# internal\n");
  let link = Filename.concat root "linked" in
  Unix.symlink target_a link;
  let w = Nema.Watcher.start ~vault_root:root in
  Fun.protect
    ~finally:(fun () -> Nema.Watcher.close w)
    (fun () ->
      let replacement = Filename.concat root "replacement" in
      Unix.symlink target_b replacement;
      Unix.rename replacement link;
      Unix.sleepf 0.2;
      let events = Nema.Watcher.poll w in
      let paths =
        List.filter_map (fun (event : Nema.Watcher.event) -> event.vault_path) events
      in
      List.iter
        (fun path ->
          Alcotest.(check bool)
            ("retarget emits " ^ path) true (List.mem path paths))
        [ "linked/old.md"; "linked/same.md"; "linked/new.md" ];
      Out_channel.with_open_bin (Filename.concat target_b "same.md") (fun oc ->
          output_string oc "# changed again\n");
      Unix.sleepf 0.2;
      let events = Nema.Watcher.poll w in
      Alcotest.(check bool)
        "new target remains watched" true
        (List.exists
           (fun (event : Nema.Watcher.event) ->
             event.vault_path = Some "linked/same.md")
           events);
      let replacement = Filename.concat root "replacement-internal" in
      Unix.symlink internal replacement;
      Unix.rename replacement link;
      Unix.sleepf 0.2;
      let events = Nema.Watcher.poll w in
      List.iter
        (fun path ->
          Alcotest.(check bool)
            ("unsupported retarget deletes " ^ path) true
            (List.exists
               (fun (event : Nema.Watcher.event) ->
                 event.vault_path = Some path
                 && event.kind = Nema.Watcher.Deleted)
               events))
        [ "linked/same.md"; "linked/new.md" ];
      Alcotest.(check bool)
        "retarget diagnostic" true
        (Nema.Watcher.take_diagnostics w <> []);
      Alcotest.(check bool)
        "unsupported retarget emits no duplicate" false
        (List.exists
           (fun (event : Nema.Watcher.event) ->
             event.vault_path = Some "linked/internal.md")
           events))

let test_watcher_excludes_runtime_obsidian_and_file_symlink () =
  skip_if_no_inotify ();
  let root = Filename.temp_file "nema-w-excluded-root" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let alias = Filename.concat root "alias.md" in
  Out_channel.with_open_bin alias (fun oc -> output_string oc "# original\n");
  let outside_file = Filename.temp_file "nema-w-file-target" ".md" in
  Out_channel.with_open_bin outside_file (fun oc -> output_string oc "# outside\n");
  let w = Nema.Watcher.start ~vault_root:root in
  Fun.protect
    ~finally:(fun () -> Nema.Watcher.close w)
    (fun () ->
      let outside_dir = Filename.temp_file "nema-w-obsidian" "" in
      Sys.remove outside_dir;
      Unix.mkdir outside_dir 0o755;
      Out_channel.with_open_bin (Filename.concat outside_dir "hidden.md")
        (fun oc -> output_string oc "# hidden\n");
      Unix.rename outside_dir (Filename.concat root ".obsidian");
      let notes = Filename.temp_file "nema-w-notes" "" in
      Sys.remove notes;
      Unix.mkdir notes 0o755;
      Unix.mkdir (Filename.concat notes ".obsidian") 0o755;
      Out_channel.with_open_bin
        (Filename.concat notes ".obsidian/nested.md")
        (fun oc -> output_string oc "# nested hidden\n");
      Unix.rename notes (Filename.concat root "notes");
      Unix.unlink alias;
      Unix.symlink outside_file alias;
      Unix.sleepf 0.2;
      let events = Nema.Watcher.poll w in
      Alcotest.(check bool)
        "obsidian descendant suppressed" false
        (List.exists
           (fun (event : Nema.Watcher.event) ->
             event.vault_path = Some ".obsidian/hidden.md")
           events);
      Alcotest.(check bool)
        "nested obsidian descendant suppressed" false
        (List.exists
           (fun (event : Nema.Watcher.event) ->
             event.vault_path = Some "notes/.obsidian/nested.md")
           events);
      let alias_events =
        List.filter
          (fun (event : Nema.Watcher.event) ->
            event.vault_path = Some "alias.md")
          events
      in
      Alcotest.(check bool)
        "regular file deletion retained" true
        (List.exists
           (fun (event : Nema.Watcher.event) -> event.kind = Nema.Watcher.Deleted)
           alias_events);
      Alcotest.(check bool)
        "file symlink addition suppressed" false
        (List.exists
           (fun (event : Nema.Watcher.event) -> event.kind <> Nema.Watcher.Deleted)
           alias_events))

let test_watch_intake_owns_coalescing_and_overflow () =
  let intake = Nema__Watch_intake.create () in
  Nema__Watch_intake.observe intake ~now_unix:1. ~now_mono:2.
    { Nema.Watcher.vault_path = Some ".obsidian/workspace"; kind = Nema.Watcher.Created };
  Alcotest.(check int)
    "internal event ignored" 0 (Nema__Watch_intake.pending_count intake);
  Nema__Watch_intake.observe intake ~now_unix:3. ~now_mono:4.
    { Nema.Watcher.vault_path = Some "note.md"; kind = Nema.Watcher.Created };
  Nema__Watch_intake.observe intake ~now_unix:5. ~now_mono:6.
    { Nema.Watcher.vault_path = Some "note.md"; kind = Nema.Watcher.Deleted };
  Alcotest.(check (list (pair string bool)))
    "delete supersedes earlier path event"
    [ ("note.md", true) ]
    (Nema__Watch_intake.take_pending intake);
  Nema__Watch_intake.schedule_retry intake ~now_mono:10.;
  Alcotest.(check (option (float 0.)))
    "retry deadline" (Some 11.) (Nema__Watch_intake.retry_at_mono intake);
  Nema__Watch_intake.observe intake ~now_unix:12. ~now_mono:13.
    { Nema.Watcher.vault_path = None; kind = Nema.Watcher.Overflow };
  Alcotest.(check bool) "overflow owned" true (Nema__Watch_intake.overflow intake);
  Alcotest.(check bool)
    "overflow degrades watcher" true
    (Nema__Watch_intake.status intake = Nema.Health.Watcher_degraded);
  Alcotest.(check (option (float 0.)))
    "overflow clears retry" None (Nema__Watch_intake.retry_at_mono intake)

let () =
  Alcotest.run "nema-watcher"
    [
      ( "inotify",
        [
          Alcotest.test_case "raw" `Quick test_raw_inotify;
          Alcotest.test_case "watcher create" `Quick test_watcher_create;
          Alcotest.test_case "populated directory move" `Quick
            test_watcher_populated_directory_move;
          Alcotest.test_case "directory symlink lifecycle" `Quick
            test_watcher_directory_symlink_lifecycle;
          Alcotest.test_case "internal directory symlink excluded" `Quick
            test_watcher_excludes_internal_directory_symlink;
          Alcotest.test_case "directory symlink retarget" `Quick
            test_watcher_directory_symlink_retarget;
          Alcotest.test_case "runtime exclusions" `Quick
            test_watcher_excludes_runtime_obsidian_and_file_symlink;
          Alcotest.test_case "intake coalescing and overflow" `Quick
            test_watch_intake_owns_coalescing_and_overflow;
        ] );
    ]
