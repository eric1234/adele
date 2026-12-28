#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv, char **envp) {
  char cwd[PATH_MAX];
  if (argc != 4 || strcmp(argv[1], "two words") ||
      strcmp(argv[2], "$HOME; $(false) | *") || strcmp(argv[3], "") ||
      !getcwd(cwd, sizeof(cwd)) || strcmp(cwd, "/") ||
      !envp[0] || strcmp(envp[0], "LC_ALL=C") || envp[1] ||
      getchar() != EOF || !feof(stdin)) return 11;

  const unsigned char out[] = {0, 0xff, 0x41, 0xc3};
  const unsigned char err[] = {0x80, 0, 0x42, 0xfe};
  fwrite(out, 1, sizeof(out), stdout);
  fwrite(err, 1, sizeof(err), stderr);
  fflush(stdout);
  fflush(stderr);
  FILE *started = fopen(FIXTURE "/started", "w");
  if (!started) return 10;
  fprintf(started, "%d\n", getpid());
  fclose(started);
  while (access(FIXTURE "/hold", F_OK) == 0) usleep(10000);
  return 37;
}
