#ifndef FAVENIO_CORE_H
#define FAVENIO_CORE_H

#include <stddef.h>
#include <stdint.h>

typedef struct FavenioSearchRun FavenioSearchRun;
typedef struct FavenioSearchEvent FavenioSearchEvent;

/* The UTF-8 executable and JSON argument array are copied during this call.
   A nonnegative stdin_fd is duplicated; the caller still owns its descriptor.
   NULL indicates an invalid argument or failure to start the worker. */
FavenioSearchRun *favenio_search_start(const char *executable,
                                     const uint8_t *arguments, size_t count,
                                     int stdin_fd);

/* One consumer per run. next blocks until a packet or the end of the stream.
   Cancel and read-only inspection can run concurrently with next.
   Release a run only after its consumer and other accesses have returned. */
FavenioSearchEvent *favenio_search_next(FavenioSearchRun *run);
void favenio_search_cancel(const FavenioSearchRun *run);
void favenio_search_force_cancel(const FavenioSearchRun *run);
uint32_t favenio_search_pid(const FavenioSearchRun *run);
size_t favenio_search_peak_packets(const FavenioSearchRun *run);
size_t favenio_search_peak_bytes(const FavenioSearchRun *run);
void favenio_search_release(FavenioSearchRun *run);
uint8_t favenio_search_is_complete(const FavenioSearchRun *run);
void favenio_search_shutdown(void);

/* Info is a UTF-8 JSON object. Records are individual UTF-8 JSONL records.
   These buffers belong to the event and remain valid until its release.
   The event must be released even if the consumer discards it. */
const uint8_t *favenio_event_info(const FavenioSearchEvent *event, size_t *count);
size_t favenio_event_record_count(const FavenioSearchEvent *event);
const uint8_t *favenio_event_record(const FavenioSearchEvent *event,
                                    size_t index, size_t *count);
void favenio_event_release(FavenioSearchEvent *event);

/* Sets the active UI language ("de" or "en") for localized strings and child
   processes. Passing NULL resets to environment-based auto-detection. */
void favenio_set_language(const char *code);

#endif
