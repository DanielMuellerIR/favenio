#ifndef FAVENIO_ACTIONS_H
#define FAVENIO_ACTIONS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct FavenioActionReply FavenioActionReply;
typedef struct FavenioMaterializer FavenioMaterializer;
typedef struct FavenioMaterialization FavenioMaterialization;
typedef struct FavenioActionTask FavenioActionTask;

/* Action inputs are borrowed for the duration of the call and copied if a
   worker needs them. Results are complete UTF-8 JSON objects. Reply bytes
   belong to the reply until release; NULL denotes no result or invalid input. */
const uint8_t *favenio_action_bytes(const FavenioActionReply *, size_t *count);
void favenio_action_release(FavenioActionReply *);
FavenioActionReply *favenio_action_call(const uint8_t *, size_t);

FavenioMaterializer *favenio_materializer_create(const uint8_t *, size_t);
void favenio_materializer_cleanup(const FavenioMaterializer *);
/* May visit the owned temporary directory. Purge leaves active leases and
   all URLs published to another application in place. */
FavenioActionReply *favenio_materializer_cache_storage(const FavenioMaterializer *, bool purge);
void favenio_materializer_release(FavenioMaterializer *);
FavenioActionReply *favenio_materializer_lookup(const FavenioMaterializer *,
    const uint8_t *hit, size_t hit_count, const char *path_for_generation);
FavenioMaterialization *favenio_materialization_start(const FavenioMaterializer *,
    const uint8_t *hit, size_t hit_count, const uint8_t *options, size_t options_count);
bool favenio_materialization_immediate(const FavenioMaterialization *);
FavenioActionReply *favenio_materialization_poll(const FavenioMaterialization *);
void favenio_materialization_cancel(const FavenioMaterialization *);
void favenio_materialization_release_lease(const FavenioMaterialization *);
void favenio_materialization_release(FavenioMaterialization *);

/* One waiter per running action. next may block; cancel and pid inspection
   can run concurrently. After cancellation next discards queued events and
   waits for the worker to finish. Release only after the last caller has returned. */
FavenioActionTask *favenio_action_start(const uint8_t *options, size_t options_count,
    const uint8_t *rows, size_t rows_count, const FavenioMaterializer *);
FavenioActionReply *favenio_action_next(const FavenioActionTask *);
void favenio_action_cancel(const FavenioActionTask *);
void favenio_action_force_cancel(const FavenioActionTask *);
uint32_t favenio_action_pid(const FavenioActionTask *);
void favenio_action_task_release(FavenioActionTask *);

#endif
