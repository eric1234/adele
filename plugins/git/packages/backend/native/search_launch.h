// Linux x64, included only by the prepared Git helper. Keep the read policy
// here with the fixed argv it covers. Only a content regex is caller data.
#if __has_include(<linux/landlock.h>) && defined(SYS_landlock_create_ruleset)
#include <linux/landlock.h>
#include <sys/stat.h>

static int allow_search_reads(int rules, const char *path) {
  int fd = open(path, O_PATH | O_CLOEXEC);
  if (fd < 0) return -1;
  struct landlock_path_beneath_attr rule = {
    .allowed_access = LANDLOCK_ACCESS_FS_READ_FILE, .parent_fd = fd
  };
  int result = syscall(SYS_landlock_add_rule, rules, LANDLOCK_RULE_PATH_BENEATH,
                       &rule, 0);
  close(fd);
  return result;
}

// --no-ignore-parent disables matching, NOT opening absolute ancestor rules.
// Deny those opens even for regular files. Only the cwd and system loader
// directories are needed. This is a read fence, not a general process sandbox.
static int restrict_search_reads(const char *executable) {
  struct landlock_ruleset_attr policy = {
    .handled_access_fs = LANDLOCK_ACCESS_FS_READ_FILE
  };
  int rules = syscall(SYS_landlock_create_ruleset, &policy, sizeof(policy), 0);
  if (rules < 0 || allow_search_reads(rules, executable) ||
      allow_search_reads(rules, ".") || allow_search_reads(rules, "/usr/lib") ||
      allow_search_reads(rules, "/lib") ||
      prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) ||
      syscall(SYS_landlock_restrict_self, rules, 0)) return -1;
  return close(rules);
}

// Check names relative to real directory descriptors, including directories
// with non-UTF-8 names. Never open a FIFO or follow an alias to inspect rules.
// The sorted walker can load rules even at a pruned directory's top level.
static int check_rules(int fd, int metadata, int ancestor) {
  const char *names[] = {".gitignore", ".ignore", ".rgignore"};
  for (size_t i = 0; i < 3; ++i) {
    struct stat st;
    if (fstatat(fd, names[i], &st, AT_SYMLINK_NOFOLLOW)) {
      if (errno == ENOENT) continue;
      return -1;
    }
    if (metadata || !S_ISREG(st.st_mode)) return -1;
    if (ancestor) continue;
    // rg silently drops some ignore-file I/O errors. Verify readability under
    // the same policy, without reading contents or waiting for a writer.
    if (st.st_size > 1024 * 1024) return -1;
    int file = openat(fd, names[i], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (file < 0 || close(file)) return -1;
  }
  return 0;
}

static int check_tree(int fd, int metadata, size_t length) {
  // One directory handle per level, never an unbounded list of descendants.
  if (length >= 4096 || check_rules(fd, metadata, 0)) return -1;
  if (metadata) return close(fd);
  DIR *dir = fdopendir(fd);
  if (!dir) return -1;
  for (;;) {
    errno = 0;
    struct dirent *entry = readdir(dir);
    if (!entry) break;
    const char *name = entry->d_name;
    if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
    if (entry->d_type == DT_UNKNOWN) {
      struct stat st;
      if (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW)) return -1;
      if (!S_ISDIR(st.st_mode)) continue;
    } else if (entry->d_type != DT_DIR) continue;
    int child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (child < 0 || check_tree(child, !strcasecmp(name, ".git"),
                               length + strlen(name) + 1)) return -1;
  }
  if (errno) return -1;
  return closedir(dir);
}

static int check_ancestors(void) {
  int fd = open(".", O_PATH | O_DIRECTORY | O_CLOEXEC);
  struct stat child, lib, usr_lib;
  if (fd < 0 || fstat(fd, &child) || stat("/lib", &lib) ||
      stat("/usr/lib", &usr_lib)) return -1;
  for (;;) {
    int parent = openat(fd, "..", O_PATH | O_DIRECTORY | O_CLOEXEC);
    close(fd);
    struct stat st;
    if (parent < 0 || fstat(parent, &st)) return -1;
    if (child.st_dev == st.st_dev && child.st_ino == st.st_ino) return close(parent);
    // No ancestor may itself be covered by a loader exception.
    if ((st.st_dev == lib.st_dev && st.st_ino == lib.st_ino) ||
        (st.st_dev == usr_lib.st_dev && st.st_ino == usr_lib.st_ino)) return -1;
    if (check_rules(parent, 0, 1)) return -1;
    child = st;
    fd = parent;
  }
}

static int launch_search(char *executable, const char *mode, char *pattern) {
  int probe = !strcmp(mode, "probe-search");
  int content = !strcmp(mode, "content") || !strcmp(mode, "content-all");
  int all = !strcmp(mode, "all") || !strcmp(mode, "content-all");
  if (*executable != '/' || (!probe && !content && !all && strcmp(mode, "files")) ||
      content != (pattern != NULL) ||
      (pattern && (!*pattern || strlen(pattern) > 3 * 512 || strpbrk(pattern, "\r\n"))))
    return 64;
  if (restrict_search_reads(executable)) return 120;
  int binary = open(executable, O_PATH | O_NOFOLLOW | O_CLOEXEC);
  if (binary < 0) return 126;
  if (!probe && !all && (check_ancestors() ||
      check_tree(open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), 0, 0))) return 121;
  char *args[24] = {executable, "--no-config", "--hidden",
    "--no-ignore-parent", "--no-ignore-global", "--no-ignore-exclude",
    "--no-require-git", "--sort", "path", "--iglob", "!.git"};
  size_t n = 0;
  while (args[n]) ++n;
  if (all || probe) args[n++] = "--no-ignore";
  if (!content) {
    args[n++] = "--files";
    args[n++] = "--null";
  }
  if (content || probe) {
    args[n++] = "--json";
    args[n++] = "--line-number";
    args[n++] = "--case-sensitive";
  }
  if (probe) args[n++] = "--version";
  if (content) {
    args[n++] = "-e";
    args[n++] = pattern;
    args[n++] = "--";
    args[n++] = ".";
  }
  // Pin the selection across preflight, which can take most of the deadline.
  fexecve(binary, args, environ);
  return 126;
}
#else
static int launch_search(char *executable, const char *mode, char *pattern) {
  (void)executable;
  (void)mode;
  (void)pattern;
  return 120;
}
#endif
