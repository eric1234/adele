#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Native stand-in for a system installation. Each test owns its control files.
int main(int argc, char **argv, char **envp) {
  FILE *started = fopen(FIXTURE "/started", "w");
  if (!started) return 10;
  fprintf(started, "%d\n", getpid());
  fclose(started);
  char cwd[128];
  if (argc != 3 || strcmp(argv[1], "--no-config") ||
      strcmp(argv[2], "--version") || !getcwd(cwd, sizeof(cwd)) ||
      strcmp(cwd, "/") || !envp[0] || strcmp(envp[0], "LC_ALL=C") ||
      envp[1] || getchar() != EOF) return 11;

  while (access(FIXTURE "/hold", F_OK) == 0) usleep(10000);
  FILE *mode = fopen(FIXTURE "/mode", "r");
  int action = mode ? fgetc(mode) : 0;
  if (mode) fclose(mode);
  switch (action) {
    case 'i': puts("another program 1.2.3"); return 0;
    case 'b': puts("ripgrep 14.1"); return 0;
    case 'u': fputs("rg: unrecognized flag --no-config\n", stderr); return 2;
    case 'x': fputs("unexpected failure with --no-config\n", stderr); return 2;
    case 'f': return 127;
    case 'o': case 'e':
      for (int i = 0; i < 8193; i++) fputc('x', action == 'o' ? stdout : stderr);
      return 0;
    case 'v': puts("ripgrep 15.0.0 (rev abc123)"); return 0;
    default: puts("ripgrep 14.1.0\n\nfeatures:fixture"); return 0;
  }
}
