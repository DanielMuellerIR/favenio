#ifndef FAVENIO_FASTRA_H
#define FAVENIO_FASTRA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct FavenioFastraStop FavenioFastraStop;
typedef struct FavenioFastraResult FavenioFastraResult;

typedef void (*FavenioFastraReceive)(void *target, const uint8_t *data, size_t count);
typedef bool (*FavenioFastraLaunch)(void *context);
typedef bool (*FavenioFastraAvailable)(void *context);
typedef bool (*FavenioFastraSend)(void *context, const uint8_t *request, size_t count,
                                  double timeout, FavenioFastraReceive receive, void *target);

typedef struct {
    void *context;
    FavenioFastraLaunch launch;
    FavenioFastraAvailable available;
    FavenioFastraSend send;
} FavenioFastraTransport;

/* A stopped job can still be cleaning up. Keep the handle alive until run
   returns and all concurrent checks/cancellation calls are done. */
FavenioFastraStop *favenio_fastra_stop_new(void);
void favenio_fastra_stop_cancel(const FavenioFastraStop *stop);
bool favenio_fastra_stop_active(const FavenioFastraStop *stop);
void favenio_fastra_stop_release(FavenioFastraStop *stop);
double favenio_fastra_lifetime(void);

/* These calls borrow their inputs. Callbacks run synchronously on the calling
   thread; keep the context alive until the call returns. send may copy a single
   reply via receive during the callback. No callback buffers may be retained. */
FavenioFastraResult *favenio_fastra_validate_hit(const uint8_t *data, size_t count);
FavenioFastraResult *favenio_fastra_run(const FavenioFastraStop *stop,
                                      const uint8_t *data, size_t count,
                                      const FavenioFastraTransport *transport);

/* A late rejected ready result can be closed through its original transport.
   Its bytes and receiver identifiers belong to the result until release. */
void favenio_fastra_result_close(const FavenioFastraResult *result,
                                const FavenioFastraTransport *transport);
bool favenio_fastra_result_ok(const FavenioFastraResult *result);
const uint8_t *favenio_fastra_result_bytes(const FavenioFastraResult *result, size_t *count);
void favenio_fastra_result_release(FavenioFastraResult *result);

#endif
