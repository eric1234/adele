// Linked only into the cancellation fixture. With --no-ignore the first
// fdopendir is the helper's scope preparation, before exec of the walker.
#include <dirent.h>
#include <stdio.h>
#include <unistd.h>

DIR *__wrap_fdopendir(int fd) {
  (void)fd;
  FILE *ready = fopen("preparing", "w");
  if (!ready) return NULL;
  fprintf(ready, "%d\n", getpid());
  fclose(ready);
  for (;;) pause();
}
