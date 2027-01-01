#include "ArchiveBridge.h"
#include <archive.h>
#include <archive_entry.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

// The caller owns a fresh private staging directory. Reject traversal and links.
static int safe_name(const char *p) {
    if (!p || !*p || *p == '/' || strchr(p, '\\') || strchr(p, ':')) return 0;
    while (*p) {
        while (*p == '/') p++;
        const char *q = p;
        while (*p && *p != '/') p++;
        if (p-q == 2 && q[0]=='.' && q[1]=='.') return 0;
    }
    return 1;
}
static void seterr(char *out, size_t size, const char *message) {
    if (size) snprintf(out,size,"%s",message ? message : "Archive error");
}
static int has_suffix_ci(const char *name, const char *suffix) {
    size_t n=strlen(name), s=strlen(suffix);
    return n>s && strcasecmp(name+n-s,suffix)==0;
}
/* Single-file compression (nota.txt.gz): libarchive needs its "raw" format,
 * which format_all deliberately omits because it would match any file and
 * mask corrupt archives. Enable raw only when the name says the whole file
 * is one compressed stream (not .tar.gz and friends, which are real tars). */
/* Length of the name without a trailing raw-parts suffix (.001, .002, ...),
 * so nota.txt.gz.001 is still recognized as single-file compression. */
static size_t effective_name_length(const char *base) {
    size_t n=strlen(base);
    size_t digits=0;
    while (digits<n && base[n-1-digits]>='0' && base[n-1-digits]<='9') digits++;
    if (digits>=3 && digits<n && base[n-1-digits]=='.') return n-digits-1;
    return n;
}
static int is_single_compression(const char *path) {
    if (!path) return 0;
    const char *base=strrchr(path,'/');
    base=base ? base+1 : path;
    char name[1024];
    size_t length=effective_name_length(base);
    if (length>=sizeof(name)) return 0;
    memcpy(name,base,length); name[length]='\0';
    static const char *exts[]={".gz",".bz2",".xz",".lzma",".zst",".lz4",".lz",".z",NULL};
    for (int i=0;exts[i];i++) {
        if (!has_suffix_ci(name,exts[i])) continue;
        size_t stem=strlen(name)-strlen(exts[i]);
        if (stem>=4 && strncasecmp(name+stem-4,".tar",4)==0) return 0;
        return 1;
    }
    return 0;
}
static void register_readers(struct archive *a, const char **paths) {
    archive_read_support_filter_all(a);
    archive_read_support_format_all(a);
    if (paths && is_single_compression(paths[0])) archive_read_support_format_raw(a);
}
/* The raw format names its only entry "data". Recover the real name from the
 * archive file name (nota.txt.gz -> nota.txt), sanitized like any entry. */
static void derived_raw_name(const char *path, char *out, size_t size) {
    const char *base=path ? strrchr(path,'/') : NULL;
    base=base ? base+1 : (path ? path : "");
    size_t length=effective_name_length(base);
    if (length>=size) length=size-1;
    memcpy(out,base,length); out[length]='\0';
    char *dot=strrchr(out,'.');
    if (dot && dot!=out) *dot='\0';
    for (char *p=out;*p;p++) if (*p=='\\' || *p==':' || *p=='/') *p='_';
    if (!safe_name(out)) snprintf(out,size,"data");
}
static int is_raw_format(struct archive *a) {
    const char *format=archive_format_name(a);
    return format && strcmp(format,"raw")==0;
}
// Require the ZIP end-of-central-directory marker in the final volume.
// Streaming ZIP readers can otherwise accept an archive missing its directory.
static int zip_end_present(const char **paths) {
    unsigned char signature[4];
    FILE *f=fopen(paths[0],"rb");
    if (!f) return 0;
    size_t n=fread(signature,1,4,f); fclose(f);
    if (n<4 || signature[0]!='P' || signature[1]!='K') return 1; // RAR
    size_t last=0; while(paths[last+1]) last++;
    f=fopen(paths[last],"rb"); if(!f) return 0;
    if(fseeko(f,0,SEEK_END)!=0) { fclose(f); return 0; }
    off_t size=ftello(f);
    if(size<22) { fclose(f); return 0; }
    size_t length=(size>65557) ? 65557 : (size_t)size;
    unsigned char *tail=malloc(length);
    if(!tail) { fclose(f); return 0; }
    int valid=0;
    if(fseeko(f,-(off_t)length,SEEK_END)==0 && fread(tail,1,length,f)==length) {
        for(size_t i=length-22;;i--) {
            if(!memcmp(tail+i,"PK\005\006",4)) {
                size_t comment=(size_t)tail[i+20]+256u*tail[i+21];
                if(i+22+comment==length) { valid=1; break; }
            }
            if(i==0) break;
        }
    }
    free(tail); fclose(f); return valid;
}
static int extract_impl(const char **paths, const char *root, const char *password,
               const uint64_t *indices, const char **names, size_t selected_count, uint64_t max_output,
               td_archive_progress progress, void *context, char *error, size_t error_size) {
    if (!paths || !paths[0] || !zip_end_present(paths)) { seterr(error,error_size,"Incomplete ZIP: missing final directory"); return -1; }
    // iOS exposes its container through /var -> /private/var. Resolve only
    // the trusted, freshly created staging root; never resolve archive entries.
    // Keep libarchive's symlink/traversal checks enabled for every output.
    char *canonical_root=realpath(root,NULL);
    if (!canonical_root) { seterr(error,error_size,"Cannot resolve extraction destination"); return -1; }
    root=canonical_root;
    struct archive *a = archive_read_new(), *disk = archive_write_disk_new();
    struct archive_entry *entry;
    uint64_t written=0;
    uint64_t declared_total=0;
    uint64_t last_space_check=0;
    int count=0, status, result=-1;
    uint64_t ordinal=0; size_t matched=0;
    if (!a || !disk) { seterr(error,error_size,"Out of memory"); goto done; }
    // Register every format/filter compiled into this libarchive build, plus
    // the raw format only for single-file compression names (see above).
    register_readers(a,paths);
    if (password && *password) archive_read_add_passphrase(a,password);
    archive_write_disk_set_options(disk, ARCHIVE_EXTRACT_SECURE_SYMLINKS |
          ARCHIVE_EXTRACT_SECURE_NODOTDOT | ARCHIVE_EXTRACT_NO_OVERWRITE);
    if (archive_read_open_filenames(a,paths,128*1024)!=ARCHIVE_OK) {
        seterr(error,error_size,archive_error_string(a)); goto done;
    }
    char raw_name[1024];
    derived_raw_name(paths[0],raw_name,sizeof(raw_name));
    while ((status=archive_read_next_header(a,&entry))==ARCHIVE_OK) {
        if (progress && !progress(context,written,count)) {
            seterr(error,error_size,"Cancelled"); goto done;
        }
        const char *path=archive_entry_pathname(entry);
        if (path && strcmp(path,"data")==0 && is_raw_format(a)) path=raw_name;
        uint64_t current=ordinal++;
        if (indices) {
            if (matched>=selected_count) break;
            if (current != indices[matched]) {
                if (archive_read_data_skip(a)!=ARCHIVE_OK) { seterr(error,error_size,archive_error_string(a)); goto done; }
                continue;
            }
            if (!path || strcmp(path,names[matched])!=0) { seterr(error,error_size,"Archive changed since listing"); goto done; }
            matched++;
        }

        mode_t kind=archive_entry_filetype(entry);
        if (!safe_name(path) || archive_entry_symlink(entry) || archive_entry_hardlink(entry)
            || (kind!=AE_IFREG && kind!=AE_IFDIR)) {
            seterr(error,error_size,"Unsafe archive entry (path or link)"); goto done;
        }
        if (archive_entry_is_encrypted(entry)>0 && (!password || !*password)) {
            seterr(error,error_size,"Password required"); goto done;
        }
        if (kind==AE_IFREG && archive_entry_size_is_set(entry) && archive_entry_size(entry)>0) {
            uint64_t entry_size=(uint64_t)archive_entry_size(entry);
            if (max_output && entry_size>max_output) { seterr(error,error_size,"Preview size limit"); goto done; }
            if (UINT64_MAX-declared_total < entry_size) {
                seterr(error,error_size,"Archive output size overflow"); goto done;
            }
            declared_total += entry_size;
            struct statvfs fs;
            if (statvfs(root,&fs)==0) {
                uint64_t available=(uint64_t)fs.f_bavail*(uint64_t)fs.f_frsize;
                const uint64_t reserve=512ULL*1024ULL*1024ULL;
                uint64_t remaining=declared_total>written ? declared_total-written : 0;
                if (available < reserve || remaining > available-reserve) {
                    seterr(error,error_size,"Insufficient free disk space for the remaining extracted data"); goto done;
                }
            }
        }
        size_t n=strlen(root)+strlen(path)+2;
        char *full=malloc(n);
        if (!full) { seterr(error,error_size,"Out of memory"); goto done; }
        snprintf(full,n,"%s/%s",root,path);
        archive_entry_set_pathname(entry,full); free(full);
        archive_entry_set_perm(entry,kind==AE_IFDIR ? 0700 : 0600);
        if (archive_write_header(disk,entry)!=ARCHIVE_OK) {
            seterr(error,error_size,archive_error_string(disk)); goto done;
        }
        const void *buffer; size_t size; int64_t offset;
        while ((status=archive_read_data_block(a,&buffer,&size,&offset))==ARCHIVE_OK) {
            if (max_output && (offset<0 || (uint64_t)offset>max_output || size>max_output-(uint64_t)offset || written>max_output || size>max_output-written)) {
                seterr(error,error_size,"Preview size limit"); goto done;
            }
            if (archive_write_data_block(disk,buffer,size,offset)!=ARCHIVE_OK) {
                seterr(error,error_size,archive_error_string(disk)); goto done;
            }
            if (UINT64_MAX-written < size) { seterr(error,error_size,"Extracted byte counter overflow"); goto done; }
            written += size;
            // Recheck available space periodically for unknown-size entries and sparse files.
            if (written-last_space_check >= 256ULL*1024ULL*1024ULL) {
                last_space_check=written;
                struct statvfs fs;
                if (statvfs(root,&fs)==0) {
                    uint64_t available=(uint64_t)fs.f_bavail*(uint64_t)fs.f_frsize;
                    const uint64_t reserve=512ULL*1024ULL*1024ULL;
                    if (available < reserve) { seterr(error,error_size,"Storage Guard stopped extraction to preserve 512 MiB free space"); goto done; }
                }
            }
            if (progress && !progress(context,written,count)) {
                seterr(error,error_size,"Cancelled"); goto done;
            }
        }
        if (status!=ARCHIVE_EOF) { seterr(error,error_size,archive_error_string(a)); goto done; }
        if (archive_write_finish_entry(disk)!=ARCHIVE_OK) {
            seterr(error,error_size,archive_error_string(disk)); goto done;
        }
        count++;
    }
    if (indices && matched!=selected_count) { seterr(error,error_size,"Missing selected entries"); goto done; }
    if (status!=ARCHIVE_EOF && !(indices && matched==selected_count && status==ARCHIVE_OK)) { seterr(error,error_size,archive_error_string(a)); goto done; }
    if (!count) { seterr(error,error_size,"Empty or unreadable archive"); goto done; }
    if (archive_read_close(a)!=ARCHIVE_OK) { seterr(error,error_size,archive_error_string(a)); goto done; }
    if (archive_write_close(disk)!=ARCHIVE_OK) { seterr(error,error_size,archive_error_string(disk)); goto done; }
    result=0;
done:
    if (a) archive_read_free(a);
    if (disk) archive_write_free(disk);
    free(canonical_root);
    return result;
}

int td_extract(const char **paths,const char *root,const char *password,
               td_archive_progress progress,void *context,char *error,size_t error_size) {
    return extract_impl(paths,root,password,NULL,NULL,0,0,progress,context,error,error_size);
}
int td_extract_selected(const char **paths,const char *root,const char *password,
               const uint64_t *indices,const char **names,size_t count,
               td_archive_progress progress,void *context,char *error,size_t error_size) {
    if (!indices || !names || !count) { seterr(error,error_size,"Empty selection"); return -1; }
    for (size_t i=0;i<count;i++) if (!names[i] || (i && indices[i]<=indices[i-1])) {
        seterr(error,error_size,"Invalid selection"); return -1;
    }
    return extract_impl(paths,root,password,indices,names,count,0,progress,context,error,error_size);
}
int td_extract_preview(const char **paths,const char *root,const char *password,
               uint64_t index,const char *name,uint64_t max_output,
               td_archive_progress progress,void *context,char *error,size_t error_size) {
    if (!name || !max_output) { seterr(error,error_size,"Invalid preview"); return -1; }
    const char *names[]={name};
    return extract_impl(paths,root,password,&index,names,1,max_output,progress,context,error,error_size);
}
int td_list_archive(const char **paths,const char *password,td_archive_entry_callback callback,
                    void *context,char *error,size_t error_size) {
    if (!paths || !paths[0] || !callback || !zip_end_present(paths)) {
        seterr(error,error_size,"Incomplete or invalid archive"); return -1;
    }
    struct archive *a=archive_read_new();
    if (!a) { seterr(error,error_size,"Out of memory"); return -1; }
    register_readers(a,paths);
    if (password && *password) archive_read_add_passphrase(a,password);
    int rc=-1,status; uint64_t ordinal=0;
    struct archive_entry *e;
    if (archive_read_open_filenames(a,paths,128*1024)!=ARCHIVE_OK) goto error;
    char raw_name[1024];
    derived_raw_name(paths[0],raw_name,sizeof(raw_name));
    while ((status=archive_read_next_header(a,&e))==ARCHIVE_OK) {
        const char *path=archive_entry_pathname(e);
        if (!path) path="";
        if (strcmp(path,"data")==0 && is_raw_format(a)) path=raw_name;
        size_t len=strlen(path);
        if (len>16384 || ordinal==UINT64_MAX) {
            seterr(error,error_size,"Archive catalog exceeds safe memory limit"); goto done;
        }
        mode_t kind=archive_entry_filetype(e);
        int safe=safe_name(path) && !archive_entry_symlink(e) && !archive_entry_hardlink(e) && (kind==AE_IFREG || kind==AE_IFDIR);
        int64_t size=archive_entry_size_is_set(e)?archive_entry_size(e):-1;
        int action=callback(context,ordinal++,path,size,kind==AE_IFDIR,safe);
        if (action==2) { rc=0; goto done; }
        if (!action) {
            seterr(error,error_size,"Cancelled or invalid archive name"); goto done;
        }
        if (archive_read_data_skip(a)!=ARCHIVE_OK) goto error;
    }
    if (status!=ARCHIVE_EOF || archive_read_close(a)!=ARCHIVE_OK) goto error;
    rc=0; goto done;
error:
    seterr(error,error_size,archive_error_string(a));
done:
    archive_read_free(a); return rc;
}

/* Shared libarchive ABI helpers; Rust owns the read/write streaming loop.
 * These keep platform mode_t/statvfs/constants on the native C side. */
/* Derived name for a raw single-file stream, set by td_archive_prepare on the
 * same thread that then calls td_archive_entry_prepare (the Rust loop), so
 * the existing ABI does not change. Empty when the format is not raw. */
static _Thread_local char td_raw_entry_name[1024];
int td_archive_prepare(const char **paths, const char *root, const char *password,
                       struct archive **reader, struct archive **writer, char **canonical,
                       char *error, size_t error_size) {
    td_raw_entry_name[0]='\0';
    if (!paths || !paths[0] || !root || !zip_end_present(paths)) {
        seterr(error,error_size,"Incomplete ZIP: missing final directory"); return -1;
    }
    *canonical=realpath(root,NULL);
    if (!*canonical) { seterr(error,error_size,"Cannot resolve extraction destination"); return -1; }
    *reader=archive_read_new(); *writer=archive_write_disk_new();
    if (!*reader || !*writer) { seterr(error,error_size,"Out of memory"); return -1; }
    register_readers(*reader,paths);
    if (password && *password) archive_read_add_passphrase(*reader,password);
    archive_write_disk_set_options(*writer,ARCHIVE_EXTRACT_SECURE_SYMLINKS |
        ARCHIVE_EXTRACT_SECURE_NODOTDOT | ARCHIVE_EXTRACT_NO_OVERWRITE);
    if (archive_read_open_filenames(*reader,paths,128*1024)!=ARCHIVE_OK) {
        seterr(error,error_size,archive_error_string(*reader)); return -1;
    }
    if (is_single_compression(paths[0])) derived_raw_name(paths[0],td_raw_entry_name,sizeof(td_raw_entry_name));
    return 0;
}
int td_archive_entry_prepare(struct archive_entry *entry, const char *root, const char *password,
                             uint64_t *declared_size, char *error, size_t error_size) {
    const char *path=archive_entry_pathname(entry);
    if (td_raw_entry_name[0] && path && strcmp(path,"data")==0) path=td_raw_entry_name;
    mode_t kind=archive_entry_filetype(entry);
    if (!safe_name(path) || archive_entry_symlink(entry) || archive_entry_hardlink(entry)
        || (kind!=AE_IFREG && kind!=AE_IFDIR)) {
        seterr(error,error_size,"Unsafe archive entry (path or link)"); return -1;
    }
    if (archive_entry_is_encrypted(entry)>0 && (!password || !*password)) {
        seterr(error,error_size,"Password required"); return -1;
    }
    *declared_size=0;
    if (kind==AE_IFREG && archive_entry_size_is_set(entry) && archive_entry_size(entry)>0)
        *declared_size=(uint64_t)archive_entry_size(entry);
    size_t n=strlen(root)+strlen(path)+2;
    char *full=malloc(n);
    if (!full) { seterr(error,error_size,"Out of memory"); return -1; }
    snprintf(full,n,"%s/%s",root,path);
    archive_entry_set_pathname(entry,full); free(full);
    archive_entry_set_perm(entry,kind==AE_IFDIR ? 0700 : 0600);
    return 0;
}
int td_archive_space(const char *root, uint64_t remaining) {
    struct statvfs fs;
    if (statvfs(root,&fs)!=0) return 1; /* Swift StorageGuard also checks. */
    uint64_t available=(uint64_t)fs.f_bavail*(uint64_t)fs.f_frsize;
    const uint64_t reserve=512ULL*1024ULL*1024ULL;
    return available>=reserve && remaining<=available-reserve;
}

/* Create an unencrypted ZIP (deflate) streaming each input in blocks.
 * Inputs are opened read-only and never modified or deleted. Archive names
 * must pass safe_name (no traversal, no absolute paths, no links: symlinks
 * and special files are rejected). The caller writes to a temporary output
 * and moves it into place only on success, deleting the partial on failure. */
int td_create_zip(const char **paths,const char **names,size_t count,const char *output,
                    td_archive_progress progress,void *context,char *error,size_t error_size) {
    if (!paths || !names || !count || !output || !*output) {
        seterr(error,error_size,"Nothing to compress"); return -1;
    }
    for (size_t i=0;i<count;i++) {
        if (!paths[i] || !safe_name(names[i])) {
            seterr(error,error_size,"Unsafe archive entry name"); return -1;
        }
        if (strcmp(paths[i],output)==0) {
            seterr(error,error_size,"Output must not be one of the inputs"); return -1;
        }
        for (size_t j=0;j<i;j++) if (strcmp(names[i],names[j])==0) {
            seterr(error,error_size,"Duplicate archive entry name"); return -1;
        }
    }
    struct archive *a=archive_write_new();
    if (!a) { seterr(error,error_size,"Out of memory"); return -1; }
    int result=-1;
    uint64_t written=0;
    unsigned char *buffer=malloc(256*1024);
    if (!buffer) { seterr(error,error_size,"Out of memory"); goto done; }
    if (archive_write_set_format_zip(a)!=ARCHIVE_OK ||
        archive_write_zip_set_compression_deflate(a)!=ARCHIVE_OK ||
        archive_write_open_filename(a,output)!=ARCHIVE_OK) {
        seterr(error,error_size,archive_error_string(a)); goto done;
    }
    for (size_t i=0;i<count;i++) {
        if (progress && !progress(context,written,(int)i)) {
            seterr(error,error_size,"Cancelled"); goto done;
        }
        struct stat st;
        if (lstat(paths[i],&st)!=0) { seterr(error,error_size,"Cannot read an input file"); goto done; }
        int is_dir=S_ISDIR(st.st_mode);
        if (!is_dir && !S_ISREG(st.st_mode)) {
            seterr(error,error_size,"Only regular files and folders can be compressed"); goto done;
        }
        struct archive_entry *entry=archive_entry_new();
        if (!entry) { seterr(error,error_size,"Out of memory"); goto done; }
        archive_entry_set_pathname(entry,names[i]);
        archive_entry_set_filetype(entry,is_dir ? AE_IFDIR : AE_IFREG);
        archive_entry_set_perm(entry,(st.st_mode & 0777) ? (st.st_mode & 0777) : (is_dir ? 0755 : 0644));
        archive_entry_set_mtime(entry,st.st_mtime,0);
        archive_entry_set_size(entry,is_dir ? 0 : (int64_t)st.st_size);
        int header=archive_write_header(a,entry);
        archive_entry_free(entry);
        if (header!=ARCHIVE_OK) { seterr(error,error_size,archive_error_string(a)); goto done; }
        if (!is_dir) {
            FILE *f=fopen(paths[i],"rb");
            if (!f) { seterr(error,error_size,"Cannot read an input file"); goto done; }
            int failed=0;
            for (;;) {
                size_t n=fread(buffer,1,256*1024,f);
                if (n>0) {
                    if (archive_write_data(a,buffer,n)!=(la_ssize_t)n) {
                        seterr(error,error_size,archive_error_string(a)); failed=1; break;
                    }
                    written+=n;
                    if (progress && !progress(context,written,(int)i)) {
                        seterr(error,error_size,"Cancelled"); failed=1; break;
                    }
                }
                if (n<256*1024) {
                    if (ferror(f)) { seterr(error,error_size,"Cannot read an input file"); failed=1; }
                    break;
                }
            }
            fclose(f);
            if (failed) goto done;
        }
        if (archive_write_finish_entry(a)!=ARCHIVE_OK) {
            seterr(error,error_size,archive_error_string(a)); goto done;
        }
    }
    if (archive_write_close(a)!=ARCHIVE_OK) {
        seterr(error,error_size,archive_error_string(a)); goto done;
    }
    if (progress) progress(context,written,(int)count);
    result=0;
done:
    free(buffer);
    archive_write_free(a);
    return result;
}
