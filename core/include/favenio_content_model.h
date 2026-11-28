#ifndef FAVENIO_CONTENT_MODEL_H
#define FAVENIO_CONTENT_MODEL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "favenio_hits.h"

typedef struct {
    uint64_t device, inode, size;
    int64_t modified_seconds, modified_nanoseconds;
    int64_t changed_seconds, changed_nanoseconds;
} FavenioContentStatFacts;

/* 0 = Quellengeneration, 1 = Dokumentposition, 2 = Fundstellenvorschau.
   Der Aufrufer gibt Ergebnisdaten mit favenio_hits_buffer_free frei. */
FavenioHitsBuffer favenio_content_parse(uint8_t kind, FavenioHitSlice json,
                                       FavenioHitSlice encoding);
FavenioHitsBuffer favenio_content_current_generation(FavenioHitSlice path, bool local_only);
FavenioHitsBuffer favenio_content_stat_generation(FavenioContentStatFacts facts);
bool favenio_content_validate_finder(FavenioHitSlice json, bool in_archive, bool has_size,
                                    int64_t size, bool has_modified, double modified);

#endif
