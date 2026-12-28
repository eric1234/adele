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

// Flush records before waiting so a bounded consumer must stop a live process.
static int enumerate(const char *name, const char *cwd) {
  FILE *records = fopen(name, "rb");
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
  if (access("empty", F_OK) == 0) {
    FILE *ready = fopen("ready", "w");
    if (!ready) return 12;
    fprintf(ready, "%d\n", getpid());
    fclose(ready);
    action = '1';
  }
  if (action == 'd') fprintf(stderr, "traversal warning: %s\n", cwd);
  if (action == 'e') {
    for (int i = 0; i < 8193; i++) fputc('x', stderr);
  }
  while (access("hold", F_OK) == 0) usleep(10000);
  return action == '1' || action == '2' ? action - '0' : 0;
}

// Native stand-in for a system installation. Each test owns its control files.
int main(int argc, char **argv, char **envp) {
  const char *expected[] = {
    FIXTURE "/installed/rg", "--no-config", "--hidden",
    "--no-ignore-parent", "--no-ignore-global", "--no-ignore-exclude",
    "--no-require-git", "--sort", "path", "--iglob", "!.git"
  };
  const int common = sizeof(expected) / sizeof(expected[0]);
  if (argc < common + 2) return 11;
  for (int i = 0; i < common; i++) {
    if (strcmp(argv[i], expected[i])) return 11;
  }
  int all = !strcmp(argv[common], "--no-ignore");
  int n = common + all;
  int files = !strcmp(argv[n], "--files");
  if (files) {
    if (++n == argc || strcmp(argv[n++], "--null")) return 11;
  }
  int probe = files && n < argc && !strcmp(argv[n], "--json");
  FILE *launches = fopen(FIXTURE "/launches", "a");
  if (!launches) return 10;
  fputc(probe ? 'P' : files ? 'F' : 'C', launches);
  fclose(launches);
  if (files && !probe) {
    while (n < argc && !strncmp(argv[n], "--glob=!/{", 10)) ++n;
    if (n != argc) return 11;
  }
  if (!files || probe) {
    if (argc - n < 3 || strcmp(argv[n++], "--json") ||
        strcmp(argv[n++], "--line-number") || strcmp(argv[n++], "--case-sensitive")) return 11;
    if (probe) {
      if (!all || argc - n != 2 || strcmp(argv[n++], "--glob=!/{probe}") ||
          strcmp(argv[n], "--version")) return 11;
    } else {
      const char radius[] = {read_mode(FIXTURE "/context"), 0};
      if (*radius && (*radius < '1' || *radius > '5' || argc - n < 2 ||
                      strcmp(argv[n++], "--context") || strcmp(argv[n++], radius)))
        return 11;
      FILE *exclusions = fopen(FIXTURE "/exclusions", "wb");
      if (!exclusions) return 12;
      while (n < argc && !strncmp(argv[n], "--glob=!/{", 10)) {
        fprintf(exclusions, "%s%c", argv[n++], 0);
      }
      fclose(exclusions);
      if (argc - n != 4 || strcmp(argv[n++], "-e") ||
          strcmp(argv[n++], "--version") || strcmp(argv[n++], "--") ||
          strcmp(argv[n], ".")) return 11;
    }
  }
  char cwd[PATH_MAX];
  char expected_cwd[PATH_MAX] = ROOT;
  FILE *directory = fopen(FIXTURE "/cwd", "r");
  if (directory) {
    if (!fgets(expected_cwd, sizeof(expected_cwd), directory)) return 11;
    fclose(directory);
  }
  if (!getcwd(cwd, sizeof(cwd)) || strcmp(cwd, probe ? "/" : expected_cwd) ||
      !envp[0] || strcmp(envp[0], "LC_ALL=C") || envp[1] || getchar() != EOF)
    return 11;

  // Only observe the traversal cwd (even for /). Keep all controls in the fixture.
  if (!probe && chdir(ROOT)) return 11;
  FILE *started = fopen(probe ? FIXTURE "/started" : "started", "w");
  if (!started) return 10;
  fprintf(started, "%d\n", getpid());
  fclose(started);
  if (!probe) return enumerate(files ? (all ? "all" : "files") :
                                       (all ? "content-all" : "content"), cwd);

  while (access(FIXTURE "/hold", F_OK) == 0) usleep(10000);
  int action = read_mode(FIXTURE "/mode");
  switch (action) {
    case 'i': puts("another program 1.2.3"); return 0;
    case 'b': puts("ripgrep 14.1"); return 0;
    case 'u': fputs("rg: unrecognized flag --json\n", stderr); return 2;
    case 'x': fputs("unexpected failure with --no-config\n", stderr); return 2;
    case 'f': return 127;
    case 'o': case 'e':
      for (int i = 0; i < 8193; i++) fputc('x', action == 'o' ? stdout : stderr);
      return 0;
    case 'v': puts("ripgrep 15.0.0 (rev abc123)"); return 0;
    default: puts("ripgrep 14.1.0\n\nfeatures:fixture"); return 0;
  }
}
