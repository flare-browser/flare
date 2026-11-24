// Small native host for the isolated macOS CEF acceptance probe.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <limits.h>
static void event(const char *name, const char *origin) {
  char path[PATH_MAX]; uint32_t size=sizeof(path);
  extern int _NSGetExecutablePath(char *, uint32_t *);
  if (_NSGetExecutablePath(path,&size)) exit(2);
  char *slash=strrchr(path,'/'); if (!slash) exit(2);
  strcpy(slash+1,"host.log"); FILE *f=fopen(path,"a"); if (!f) exit(2);
  fprintf(f,"{\"event\":\"%s\",\"pid\":%d,\"argv\":[\"%s\"]}\n",name,getpid(),origin); fclose(f);
}
int main(int argc, char **argv) {
  const char *origin=argc>1?argv[1]:""; event("start",origin);
  uint32_t size;
  while (fread(&size,1,4,stdin)==4) {
    if(size>1024*1024) return 2;
    char *data=malloc((size_t)size+1); if(!data) return 2;
    if(fread(data,1,size,stdin)!=size) { free(data); return 2; }
    data[size]=0;
    char prefix[64]; int n=snprintf(prefix,sizeof(prefix),"{\"pid\":%d,\"echo\":",getpid());
    uint32_t out=(uint32_t)n+size+1;
    if(fwrite(&out,1,4,stdout)!=4 || fwrite(prefix,1,(size_t)n,stdout)!=(size_t)n || fwrite(data,1,size,stdout)!=size || fwrite("}",1,1,stdout)!=1 || fflush(stdout)) {free(data);return 2;}
    free(data);
  }
  event("end",origin); return 0;
}
