#define _GNU_SOURCE
#include <stdio.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <dirent.h>
#include <sys/stat.h>
#include <errno.h>

// npm maintains its own symlinks. The Android shell runs this APK executable,
// which passes the original JS entry to Node without changing package contents.
static int entry(const char *bin, const char *name, char *file) {
    char path[PATH_MAX];
    if (snprintf(path,sizeof(path),"%s/%s",bin,name) >= (int)sizeof(path)) return 0;
    if (!realpath(path,file)) return 0;
    struct stat st;
    if (stat(file,&st) || !S_ISREG(st.st_mode)) return 0;
    return 1;
}
static void script_shell(char **args, const char *runner) {
    const char *path = getenv("PATH");
    char *paths = strdup(path ? path : "/system/bin"), *tail = paths, *dir;
    char *expanded = NULL;
    size_t size = 0;
    FILE *f = open_memstream(&expanded,&size);
    if (!f) exit(1);
    while ((dir = strsep(&tail,":"))) {
        size_t n = strlen(dir);
        if (!n) continue;
        if (n>=5 && !strcmp(dir+n-5,"/.bin")) {
            DIR *d = opendir(dir);
            if (d) {
                char links[PATH_MAX];
                if (snprintf(links,sizeof(links),"%s/.moze",dir) < (int)sizeof(links)) {
                    struct stat st;
                    mkdir(links,0700);
                    if (!lstat(links,&st) && S_ISDIR(st.st_mode)) {
                        for (struct dirent *e; (e=readdir(d));) {
                            if (e->d_name[0]=='.') continue;
                            char link[PATH_MAX];
                            if (snprintf(link,sizeof(link),"%s/%s",links,e->d_name) >= (int)sizeof(link)) continue;
                            char dst[PATH_MAX];
                            ssize_t len=readlink(link,dst,sizeof(dst)-1);
                            if(len>=0) { dst[len]=0; if(strcmp(dst,runner)) unlink(link); }
                            symlink(runner,link);
                        }
                        fprintf(f,"%s:",links);
                    }
                }
                closedir(d);
            }
        }
        fprintf(f,"%s:",dir);
    }
    fclose(f);
    if (size) expanded[size-1]=0;
    setenv("PATH",expanded,1);
    args[0]="sh";
    execv("/system/bin/sh",args);
    perror("script shell"); exit(126);
}

int main(int argc, char **argv) {
    const char *name = strrchr(argv[0],'/');
    name = name ? name+1 : argv[0];
    char self[PATH_MAX], node[PATH_MAX], file[PATH_MAX];
    ssize_t sz=readlink("/proc/self/exe",self,sizeof(self)-1);
    if (sz<1) return 126;
    self[sz]=0;
    if (!strcmp(name,"libmozeexec.so")) script_shell(argv,self);
    strcpy(node,self);
    strcpy(strrchr(node,'/')+1,"libnode.so");
    const char *home = getenv("HOME"), *root = getenv("OMB_APP_DIR");
    if (!home || !*home) return 126;
    if (!strcmp(name,"npm") || !strcmp(name,"npx")) {
        if (!root || snprintf(file,sizeof(file),"%s/app/npm/moze-%s.cjs",root,name)>=(int)sizeof(file)) return 126;
    } else {
        int found = 0;
        char *paths=strdup(getenv("PATH") ?: ""), *tail=paths,*dir;
        while ((dir=strsep(&tail,":"))) {
            size_t len=strlen(dir);
            if (len>=11 && !strcmp(dir+len-11,"/.bin/.moze")) {
                dir[len-6]=0;
                if (entry(dir,name,file)) {found=1;break;}
            }
        }
        if (!found) {
            char bin[PATH_MAX];
            if (snprintf(bin,sizeof(bin),"%s/.moze-npm/bin",home) >= (int)sizeof(bin) || !entry(bin,name,file)) {
                fprintf(stderr,"%s: command not installed\n",name); return 127;
            }
        }
    }
    FILE *stream=fopen(file,"rb");
    if (!stream) {perror(file);return 127;}
    char head[256]={0};
    fread(head,1,sizeof(head)-1,stream); fclose(stream);
    head[strcspn(head,"\r\n")]=0;
    if(!memcmp(head,"\177ELF",4)) {
        fprintf(stderr,"%s: this package requires a native executable not provided by this APK\n",name); return 126;
    }
    char **cmd=calloc(argc+2,sizeof(char*));
    cmd[0]=(!strncmp(head,"#!",2) && strstr(head,"/sh") && !strstr(head,"node")) ? "/system/bin/sh" : node;
    cmd[1]=file;
    for(int i=1;i<argc;i++) cmd[i+1]=argv[i];
    execv(cmd[0],cmd); perror(name); return 126;
}
