#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/unixsupport.h>
#include <sys/inotify.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

#ifndef IN_NONBLOCK
#define IN_NONBLOCK 00004000
#endif
#ifndef IN_CLOEXEC
#define IN_CLOEXEC 02000000
#endif

CAMLprim value nema_inotify_init1(value v_nonblock) {
  CAMLparam1(v_nonblock);
  int flags = IN_CLOEXEC;
  if (Bool_val(v_nonblock)) flags |= IN_NONBLOCK;
  int fd = inotify_init1(flags);
  if (fd == -1) uerror("inotify_init1", Nothing);
  CAMLreturn(Val_int(fd));
}

CAMLprim value nema_inotify_add_watch(value v_fd, value v_path, value v_mask) {
  CAMLparam3(v_fd, v_path, v_mask);
  int wd = inotify_add_watch(Int_val(v_fd), String_val(v_path),
                             Int32_val(v_mask));
  if (wd == -1) uerror("inotify_add_watch", v_path);
  CAMLreturn(Val_int(wd));
}

CAMLprim value nema_inotify_rm_watch(value v_fd, value v_wd) {
  CAMLparam2(v_fd, v_wd);
  if (inotify_rm_watch(Int_val(v_fd), Int_val(v_wd)) == -1)
    uerror("inotify_rm_watch", Nothing);
  CAMLreturn(Val_unit);
}

/* Event mask constants as int32 */
CAMLprim value nema_inotify_mask_modify(value unit) {
  CAMLparam1(unit);
  /* Watch directory for child file/dir changes. Do not set IN_ONLYDIR on the
     event mask in a way that suppresses file names; IN_ONLYDIR only requires
     the watch path itself to be a directory. */
  CAMLreturn(caml_copy_int32(IN_MODIFY | IN_CLOSE_WRITE | IN_MOVED_TO |
                             IN_MOVED_FROM | IN_CREATE | IN_DELETE |
                             IN_DELETE_SELF | IN_MOVE_SELF | IN_ATTRIB |
                             IN_ONLYDIR));
}

CAMLprim value nema_inotify_q_overflow(value unit) {
  CAMLparam1(unit);
  CAMLreturn(caml_copy_int32(IN_Q_OVERFLOW));
}

CAMLprim value nema_inotify_isdir(value unit) {
  CAMLparam1(unit);
  CAMLreturn(caml_copy_int32(IN_ISDIR));
}

CAMLprim value nema_inotify_create(value unit) {
  CAMLparam1(unit);
  CAMLreturn(caml_copy_int32(IN_CREATE));
}

CAMLprim value nema_inotify_delete(value unit) {
  CAMLparam1(unit);
  CAMLreturn(caml_copy_int32(IN_DELETE | IN_DELETE_SELF));
}

CAMLprim value nema_inotify_move(value unit) {
  CAMLparam1(unit);
  CAMLreturn(caml_copy_int32(IN_MOVED_FROM | IN_MOVED_TO | IN_MOVE_SELF));
}

CAMLprim value nema_inotify_ignored(value unit) {
  CAMLparam1(unit);
  CAMLreturn(caml_copy_int32(IN_IGNORED));
}

/* Parse one event from a bytes buffer at offset; returns
   (wd, mask, cookie, name, next_offset) or raises End_of_file. */
CAMLprim value nema_inotify_parse_event(value v_buf, value v_off, value v_len) {
  CAMLparam3(v_buf, v_off, v_len);
  CAMLlocal2(result, name);
  int off = Int_val(v_off);
  int len = Int_val(v_len);
  unsigned char *buf = Bytes_val(v_buf);
  if (off < 0 || len < 0 || off > len)
    caml_invalid_argument("nema_inotify_parse_event");
  size_t remaining = (size_t)(len - off);
  size_t header = sizeof(struct inotify_event);
  if (remaining < header) caml_raise_end_of_file();
  const struct inotify_event *ev =
      (const struct inotify_event *)(buf + off);
  size_t total = header + ev->len;
  if (remaining < total) caml_raise_end_of_file();
  if (ev->len > 0) {
    size_t nlen = strnlen(ev->name, ev->len);
    name = caml_alloc_string(nlen);
    memcpy((char *)String_val(name), ev->name, nlen);
  } else {
    name = caml_alloc_string(0);
  }
  result = caml_alloc_tuple(5);
  Store_field(result, 0, Val_int(ev->wd));
  Store_field(result, 1, caml_copy_int32(ev->mask));
  Store_field(result, 2, caml_copy_int32(ev->cookie));
  Store_field(result, 3, name);
  Store_field(result, 4, Val_int(off + (int)total));
  CAMLreturn(result);
}
