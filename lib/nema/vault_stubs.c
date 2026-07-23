#include <caml/mlvalues.h>
#include <caml/unixsupport.h>

#include <fcntl.h>
#include <unistd.h>

CAMLprim value nema_open_readonly_nofollow(value path)
{
  int fd = open(String_val(path), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
  if (fd == -1) uerror("open", path);
  return Val_int(fd);
}
