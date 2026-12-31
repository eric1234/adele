#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static void send_bytes(int fd, const unsigned char *data, size_t size) {
  while (size) {
    ssize_t n = write(fd, data, size);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) _exit(80);
    data += n;
    size -= n;
  }
}

static void late(int sig) {
  const unsigned char diagnostic[] = {0xff, 0, 0x80, 47};
  send_bytes(2, diagnostic, sizeof(diagnostic));
  _exit(47);
}

static void *produce(void *arg) {
  int fd = arg ? 2 : 1;
  size_t total = fd == 1 ? 10 * 1024 * 1024 + 37 : 9 * 1024 * 1024 + 19;
  const unsigned char prefix[] = {0xef, 0xbb, 0xbf, 0, 0xff, 0x80};
  unsigned char block[65536];
  for (size_t offset = 0; offset < total; offset += sizeof(block)) {
    for (size_t i = 0; i < sizeof(block); i++) {
      size_t n = offset + i;
      block[i] = (n * 17 + fd) ^ (n >> 9) ^ (n >> 17);
    }
    if (!offset) memcpy(block, prefix, sizeof(prefix));
    size_t left = total - offset;
    send_bytes(fd, block, left < sizeof(block) ? left : sizeof(block));
  }
  return NULL;
}

int main(int argc, char **argv, char **envp) {
  alarm(25);
  char cwd[PATH_MAX], byte;
  if (argc < 2 || !getcwd(cwd, sizeof(cwd)) || getpgrp() != getpid() ||
      !envp[0] || strcmp(envp[0], "LC_ALL=C") || envp[1] ||
      read(0, &byte, 1) != 0) return 81;
  const char *mode = argv[1];
  if (!strcmp(mode, "probe")) {
    if (argc != 3 || strcmp(argv[2], "") || strcmp(cwd, "/")) return 82;
    send_bytes(1, (const unsigned char *)"\xff\0", 2);
    send_bytes(2, (const unsigned char *)"\x80", 1);
    return access(FIXTURE "/change", F_OK) ? 37 : 38;
  }
  if (!strcmp(mode, "cwd")) {
    send_bytes(1, (const unsigned char *)cwd, strlen(cwd));
    return 23;
  }
  if (!strcmp(mode, "home-late")) {
    if (strcmp(cwd, FIXTURE "/Private-Home/x")) return 83;
    mode = "late";
  } else if (strcmp(cwd, ROOT)) return 83;
  if (!strcmp(mode, "literal")) {
    if (argc != 2053 || strcmp(argv[2], "") || strcmp(argv[3], "$HOME; $(false) | *") ||
        strcmp(argv[4], "two words")) return 84;
    for (int i = 5; i < argc; i++) {
      if (strcmp(argv[i], "--literal=012345678901234567890123456789")) return 85;
    }
    return 23;
  }
  if (!strcmp(mode, "pressure")) {
    pthread_t writer;
    if (pthread_create(&writer, NULL, produce, &writer)) return 86;
    produce(NULL);
    if (pthread_join(writer, NULL)) return 87;
    return 23;
  }
  if (!strcmp(mode, "late")) {
    signal(SIGTERM, late);
  } else {
    signal(SIGTERM, SIG_IGN);
    if (!strcmp(mode, "busy")) {
      static const unsigned char block[65536];
      send_bytes(1, block, sizeof(block));
      send_bytes(2, (const unsigned char *)"\xfe", 1);
      for (;;) send_bytes(1, block, sizeof(block));
    }
    if (!strcmp(mode, "tree") || !strcmp(mode, "natural")) {
      pid_t child = fork();
      if (child < 0) return 88;
      if (!child) {
        alarm(25);
        for (;;) pause();
      }
      FILE *file = fopen(FIXTURE "/descendant", "w");
      if (!file) return 89;
      fprintf(file, "%d\n", child);
      fclose(file);
    }
    send_bytes(2, (const unsigned char *)"\0\xfe", 2);
  }
  send_bytes(1, (const unsigned char *)"ready\0suffix", 12);
  if (!strcmp(mode, "natural")) return 23;
  for (;;) pause();
}
