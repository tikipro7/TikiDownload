#include "../TikiDownload/ArchiveBridge.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
static uint64_t selected;
static int found, entries;
static int cb(void *ctx,uint64_t idx,const char *name,int64_t size,int dir,int safe) {
    (void)ctx; (void)dir;
    entries++;
    if (strcmp(name,"folder/wanted.txt")==0 && size==6 && safe) { selected=idx; found=1; }
    if (strcmp(name,"../escape.txt")==0 && safe) return 0;
    return 1;
}
static int page_cb(void *ctx,uint64_t idx,const char *name,int64_t size,int dir,int safe) {
    (void)name; (void)size; (void)dir; (void)safe;
    int *count=ctx; ++*count; return idx==1 ? 2 : 1;
}
int main(int argc,char **argv) {
    if(argc!=5) return 2;
    const char *paths[]={argv[1],NULL};
    char error[2048]={0};
    if(td_list_archive(paths,"",cb,NULL,error,sizeof(error)) || !found || entries!=4) {
        fprintf(stderr,"list failed: %s (%d entries)\n",error,entries); return 1;
    }
    int count=0;
    if(td_list_archive(paths,"",page_cb,&count,error,sizeof(error)) || count!=2) return 1;
    const char *names[]={"folder/wanted.txt"};
    if(td_extract_selected(paths,argv[2],"",&selected,names,1,NULL,NULL,error,sizeof(error))) {
        fprintf(stderr,"selection failed: %s\n",error); return 1;
    }
    const char *wrong[]={"folder/changed.txt"};
    if(!td_extract_selected(paths,argv[3],"",&selected,wrong,1,NULL,NULL,error,sizeof(error))) return 1;
    if(!td_extract_preview(paths,argv[3],"",selected,names[0],3,NULL,NULL,error,sizeof(error))) return 1;
    if(td_extract_preview(paths,argv[4],"",selected,names[0],16,NULL,NULL,error,sizeof(error))) return 1;
    puts("Explorer: list, safe selection, and mismatch rejection passed");
    return 0;
}
