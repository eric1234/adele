// Linux x64, included only by the prepared Git helper. Keep the read policy
// here with the argv it covers. Only a content regex and literal scope are data.
#if __has_include(<linux/landlock.h>) && defined(SYS_landlock_create_ruleset)
#include <linux/landlock.h>
#include <sys/stat.h>

static int allow_search_fd(int rules, int fd) {
  struct landlock_path_beneath_attr rule = {
    .allowed_access = LANDLOCK_ACCESS_FS_READ_FILE, .parent_fd = fd
  };
  return syscall(SYS_landlock_add_rule, rules, LANDLOCK_RULE_PATH_BENEATH,
                 &rule, 0);
}

static int allow_search_reads(int rules, const char *path) {
  int fd = open(path, O_PATH | O_CLOEXEC);
  if (fd < 0 || allow_search_fd(rules, fd)) return -1;
  return close(fd);
}

// --no-ignore-parent disables matching, NOT opening absolute ancestor rules.
// Deny those opens even for regular files. Only the cwd and system loader
// directories are needed. This is a read fence, not a general process sandbox.
static int search_rules(const char *executable) {
  struct landlock_ruleset_attr policy = {
    .handled_access_fs = LANDLOCK_ACCESS_FS_READ_FILE
  };
  int rules = syscall(SYS_landlock_create_ruleset, &policy, sizeof(policy), 0);
  if (rules < 0 || allow_search_reads(rules, executable) ||
      allow_search_reads(rules, "/usr/lib") || allow_search_reads(rules, "/lib"))
    return -1;
  return rules;
}

static int restrict_search_reads(int rules) {
  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) ||
      syscall(SYS_landlock_restrict_self, rules, 0)) return -1;
  return close(rules);
}

// Check names relative to real directory descriptors, including directories
// with non-UTF-8 names. Never open a FIFO or follow an alias to inspect rules.
// The sorted walker can load rules even at a pruned directory's top level.
static int check_rules(int fd, int metadata, int ancestor, int grant) {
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
    if (file < 0 || (grant >= 0 && allow_search_fd(grant, file)) || close(file))
      return -1;
  }
  return 0;
}

static int check_tree(int fd, int metadata, size_t length) {
  // One directory handle per level, never an unbounded list of descendants.
  if (length >= 4096 || check_rules(fd, metadata, 0, -1)) return -1;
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
    if (check_rules(parent, 0, 1, -1)) return -1;
    child = st;
    fd = parent;
  }
}

// Only immediate siblings of the selected components need pruning. Bound
// generated argv (including NULs), not the number of entries under the target.
#define MAX_EXCLUSIONS 2048
static char exclusions[64 * 1024];

// One anchored negative override. A single brace alternative keeps even
// trailing Unicode whitespace inside the literal (rg trims bare globs).
// Preserve bytes: rg rejects non-UTF-8 --glob values before traversal.
static char *exclude_sibling(char *out, const char *scope, size_t prefix,
                             const char *name) {
  const char start[] = "--glob=!/{";
  char *end = exclusions + sizeof(exclusions);
  if ((size_t)(end - out) < sizeof(start) + 1) return NULL;
  memcpy(out, start, sizeof(start) - 1);
  out += sizeof(start) - 1;
  size_t length = prefix + strlen(name);
  for (size_t i = 0; i < length; ++i) {
    char c = i < prefix ? scope[i] : name[i - prefix];
    int escape = strchr("\\*?[]{},", c) != NULL;
    if (end - out < 3 + escape) return NULL; // byte, closing brace and NUL
    if (escape) *out++ = '\\';
    *out++ = c;
  }
  *out++ = '}';
  *out++ = '\0';
  return out;
}

// Layer a narrower read fence over the cwd policy. In particular, a sibling
// created after readdir has no exclusion, but gets no source-read permission.
static int prepare_scope(const char *executable, const char *scope, int directory,
                         int all, char **args, size_t *n) {
  char path[4097];
  if (strlen(scope) >= sizeof(path)) return 122;
  char *remaining = strcpy(path, scope);
  char *out = exclusions;
  size_t count = 0;
  int rules = search_rules(executable);
  int fd = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (rules < 0 || fd < 0) return 122;
  while (remaining) {
    char *part = strsep(&remaining, "/");
    if (!*part || !strcmp(part, ".") || !strcmp(part, "..") ||
        !strcasecmp(part, ".git")) return 122;
    if (!all && check_rules(fd, 0, 0, rules)) return 121;
    DIR *dir = fdopendir(fd);
    if (!dir) return 122;
    int found = 0;
    for (;;) {
      errno = 0;
      struct dirent *entry = readdir(dir);
      if (!entry) break;
      const char *name = entry->d_name;
      if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
      if (!strcmp(name, part)) {
        found = 1;
        continue;
      }
      if (count++ == MAX_EXCLUSIONS) return 123;
      args[(*n)++] = out;
      out = exclude_sibling(out, scope, part - path, name);
      if (!out) return 123;
    }
    if (errno || !found) return 122;
    fd = openat(fd, part, O_NOFOLLOW | O_CLOEXEC |
                (remaining ? O_RDONLY | O_DIRECTORY : O_PATH));
    if (closedir(dir) || fd < 0) return 122;
  }
  // Check access even for an ignored scope. O_PATH never reads a file, waits
  // for a FIFO writer or follows a final symlink; require the observed kind.
  struct stat st;
  if (fstat(fd, &st) || (directory ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode)) ||
      faccessat(fd, "", directory ? R_OK | X_OK : R_OK, AT_EMPTY_PATH) ||
      allow_search_fd(rules, fd) || close(fd) || restrict_search_reads(rules))
    return 122;
  return 0;
}

static int launch_search(char *executable, const char *mode, char *pattern,
                         const char *kind, const char *scope) {
  int probe = !strcmp(mode, "probe-scoped-search");
  int content = !strcmp(mode, "content") || !strcmp(mode, "content-all");
  int all = !strcmp(mode, "all") || !strcmp(mode, "content-all");
  if (*executable != '/' || (!probe && !content && !all && strcmp(mode, "files")) ||
      content != (pattern != NULL) ||
      (scope && (!content || (strcmp(kind, "file") && strcmp(kind, "directory")))) ||
      (pattern && (!*pattern || strlen(pattern) > 3 * 512 || strpbrk(pattern, "\r\n"))))
    return 64;
  // The version-only probe has no Environment scope. Exercise the required
  // Landlock stacking depth with its usual cwd policy.
  for (int layer = 0; layer < (probe ? 2 : 1); ++layer) {
    int rules = search_rules(executable);
    if (rules < 0 || allow_search_reads(rules, ".") || restrict_search_reads(rules))
      return 120;
  }
  int binary = open(executable, O_PATH | O_NOFOLLOW | O_CLOEXEC);
  if (binary < 0) return 126;
  if (!probe && !all && (check_ancestors() ||
      check_tree(open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), 0, 0))) return 121;
  char *args[24 + MAX_EXCLUSIONS] = {executable, "--no-config", "--hidden",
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
  if (probe) {
    args[n++] = "--glob=!/{probe}";
    args[n++] = "--version";
  }
  if (scope) {
    int error = prepare_scope(executable, scope, !strcmp(kind, "directory"),
                              all, args, &n);
    if (error) return error;
  }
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
static int launch_search(char *executable, const char *mode, char *pattern,
                         const char *kind, const char *scope) {
  (void)executable;
  (void)mode;
  (void)pattern;
  (void)kind;
  (void)scope;
  return 120;
}
#endif
