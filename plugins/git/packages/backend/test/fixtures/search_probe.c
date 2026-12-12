#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int read_mode(const char *path) {
  FILE *mode = fopen(path, "r");
  if (!mode) return 0;
  int action = fgetc(mode);
  fclose(mode);
  return action;
}

// Enumeration can only read controls beneath the Environment root. Flush
// records before waiting so a bounded consumer must stop a live process.
static int enumerate(int all) {
  FILE *records = fopen(all ? "all" : "files", "rb");
  if (!records) return 12;
  int action = read_mode("mode");
  if (action == 's') {
    // Wait for the first byte to be consumed before completing the record.
    fputc(fgetc(records), stdout);
    fflush(stdout);
    int pending;
    do {
      if (ioctl(STDOUT_FILENO, FIONREAD, &pending)) return 13;
      if (pending) usleep(1000);
    } while (pending);
  }
  int byte;
  while ((byte = fgetc(records)) != EOF) fputc(byte, stdout);
  fclose(records);
  fflush(stdout);
  if (action == 'd') fputs("traversal warning\n", stderr);
  if (action == 'e') {
    for (int i = 0; i < 8193; i++) fputc('x', stderr);
  }
  while (access("hold", F_OK) == 0) usleep(10000);
  return action == '1' || action == '2' ? action - '0' : 0;
}

// Native stand-in for a system installation. Each test owns its control files.
int main(int argc, char **argv, char **envp) {
  const char *expected[] = {
    FIXTURE "/installed/rg", "--no-config", "--files", "--null", "--hidden",
    "--no-ignore-parent", "--no-ignore-global", "--no-ignore-exclude",
    "--no-require-git", "--sort", "path", "--iglob", "!.git", "--no-ignore",
    "--version"
  };
  const int full = sizeof(expected) / sizeof(expected[0]);
  if (argc < full - 2 || argc > full) return 11;
  for (int i = 0; i < argc; i++) {
    if (strcmp(argv[i], expected[i])) return 11;
  }
  int probe = argc == full;
  char cwd[PATH_MAX];
  if (!getcwd(cwd, sizeof(cwd)) || strcmp(cwd, probe ? "/" : ROOT) ||
      !envp[0] || strcmp(envp[0], "LC_ALL=C") || envp[1] || getchar() != EOF)
    return 11;

  FILE *started = fopen(probe ? FIXTURE "/started" : "started", "w");
  if (!started) return 10;
  fprintf(started, "%d\n", getpid());
  fclose(started);
  if (!probe) return enumerate(argc == full - 1);

  while (access(FIXTURE "/hold", F_OK) == 0) usleep(10000);
  int action = read_mode(FIXTURE "/mode");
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
