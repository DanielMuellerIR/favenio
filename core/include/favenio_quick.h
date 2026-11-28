#ifndef FAVENIO_QUICK_H
#define FAVENIO_QUICK_H

#include <stddef.h>
#include <stdint.h>

typedef struct FavenioQuickWriter FavenioQuickWriter;
typedef struct FavenioQuickResponse FavenioQuickResponse;

/* Synchronous UTF-8 JSON request, with an owned JSON response. */
FavenioQuickResponse *favenio_quick_call(const uint8_t *request, size_t count);
const uint8_t *favenio_quick_response_bytes(const FavenioQuickResponse *response, size_t *count);
void favenio_quick_response_release(FavenioQuickResponse *response);

/* The writer retains only the bounded transferable prefix. One owner per
   writer. Push returns 0 to continue, 1 when the prefix is full, 2 for invalid
   data, or 3 for capacity. Finish consumes the writer, even on failure. */
FavenioQuickWriter *favenio_quick_writer_create(const uint8_t *request, size_t count, uint8_t *error);
uint8_t favenio_quick_writer_push(FavenioQuickWriter *writer, const uint8_t *record, size_t count);
FavenioQuickResponse *favenio_quick_writer_finish(FavenioQuickWriter *writer);
void favenio_quick_writer_release(FavenioQuickWriter *writer);

#endif
