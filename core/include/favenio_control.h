#ifndef FAVENIO_CONTROL_H
#define FAVENIO_CONTROL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct FavenioControlResponse FavenioControlResponse;

typedef enum {
    FavenioControlCapabilities = 1,
    FavenioControlValidateRequest = 2,
    FavenioControlDecodeConfiguration = 3,
    FavenioControlEncodeConfiguration = 4,
    FavenioControlDecodeIdentity = 5,
    FavenioControlDecodeRecording = 6,
    FavenioControlDecodeRecordingFile = 7,
    FavenioControlEncodeRecording = 8,
    FavenioControlDecodeRecordingObject = 9
} FavenioControlOperation;

/* Input is UTF-8 JSON. metadata_fields is a JSON string array and is optional.
   No input buffers are retained. The response bytes are valid until release. */
FavenioControlResponse *favenio_control_execute(
    FavenioControlOperation operation, const uint8_t *data, size_t count,
    const uint8_t *metadata_fields, size_t metadata_count);
bool favenio_control_response_ok(const FavenioControlResponse *response);
const uint8_t *favenio_control_response_bytes(const FavenioControlResponse *response, size_t *count);
void favenio_control_response_release(FavenioControlResponse *response);

#endif
