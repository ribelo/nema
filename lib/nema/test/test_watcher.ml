let skip_if_no_inotify () =
  try
    let fd = Nema.Inotify.init ~nonblock:true in
    let dir = Filename.temp_file "nema-w" "" in
    Sys.remove dir;
    Unix.mkdir dir 0o755;
    (try ignore (Nema.Inotify.add_watch fd dir ~mask:Nema.Inotify.mask_watch)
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
  let fd = Nema.Inotify.init ~nonblock:true in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      let wd = Nema.Inotify.add_watch fd dir ~mask:Nema.Inotify.mask_watch in
      Alcotest.(check bool) "wd ok" true (wd >= 0);
      let path = Filename.concat dir "x.md" in
      Out_channel.with_open_bin path (fun oc -> output_string oc "# x\n");
      Unix.sleepf 0.2;
      let rec drain acc n =
        if n <= 0 then acc
        else
          match Nema.Inotify.read_events fd with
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

let () =
  Alcotest.run "nema-watcher"
    [
      ( "inotify",
        [
          Alcotest.test_case "raw" `Quick test_raw_inotify;
          Alcotest.test_case "watcher create" `Quick test_watcher_create;
        ] );
    ]
