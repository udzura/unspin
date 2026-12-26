#include <stdio.h>

int main(int argc, char **argv) {
  if (argc != 2) return 1;
  FILE *file = fopen(argv[1], "r");
  if (!file) return 2;
  char line[256];
  if (fgets(line, sizeof line, file) == NULL) return 3;
  fclose(file);
  fputs(line, stdout);
  return 0;
}
