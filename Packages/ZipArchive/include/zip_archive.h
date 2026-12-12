#ifndef NG_ZIP_ARCHIVE_H
#define NG_ZIP_ARCHIVE_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/// Safely extract a ZIP into destination. Returns 0 on success.
/// On failure, *error_message is malloc'd; caller frees it.
int ng_unzip(const char *zip_path, const char *destination, unsigned long long max_bytes, char **error_message);

#ifdef __cplusplus
}
#endif
#endif
