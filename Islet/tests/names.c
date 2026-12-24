// Which Darwin notifications fire? Names on stdin, hits on stdout.
#include <notify.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
int main(int c, char **v) { char b[512]; int n = 0;
  while (fgets(b, 512, stdin)) { b[strcspn(b, "\n")] = 0; char *s = strdup(b); int t;
    if (!notify_register_dispatch(s, &t, dispatch_get_main_queue(), ^(int x) { printf("FIRED %s\n", s); fflush(stdout); })) n++; }
  printf("FIRED-registered %d\n", n); fflush(stdout);
  dispatch_after(dispatch_time(0, atoi(v[1]) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(0); }); dispatch_main(); }
