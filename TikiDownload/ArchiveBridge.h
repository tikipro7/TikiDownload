#ifndef TIKI_ARCHIVE_BRIDGE_H
#define TIKI_ARCHIVE_BRIDGE_H
#include <stddef.h>
#include <stdint.h>
#include "TorrentBridge.h"
#include "SmartHTTP.h"
#include "RustCore.h"
typedef int (*td_archive_progress)(void *, uint64_t, int);
int td_extract(const char **paths, const char *root, const char *password,
               td_archive_progress progress, void *context, char *error, size_t error_size);
typedef int (*td_archive_entry_callback)(void *,uint64_t,const char *,int64_t,int,int);
int td_list_archive(const char **paths,const char *password,td_archive_entry_callback callback,
                    void *context,char *error,size_t error_size);
int td_extract_selected(const char **paths,const char *root,const char *password,
                    const uint64_t *indices,const char **names,size_t count,
                    td_archive_progress progress,void *context,char *error,size_t error_size);
int td_extract_preview(const char **paths,const char *root,const char *password,
                    uint64_t index,const char *name,uint64_t max_output,
                    td_archive_progress progress,void *context,char *error,size_t error_size);
/* Create an unencrypted ZIP (deflate) at `output` from `count` input files or
 * directories. `names[i]` is the archive-relative name for `paths[i]` and must
 * pass the same anti-traversal rules as extraction. Input files are only read.
 * Progress reports input bytes consumed and entries finished; returning 0 from
 * the callback cancels. On failure the caller removes the partial output. */
int td_create_zip(const char **paths,const char **names,size_t count,const char *output,
                    td_archive_progress progress,void *context,char *error,size_t error_size);
#endif
