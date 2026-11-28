#ifndef FAVENIO_CONFIGURATION_H
#define FAVENIO_CONFIGURATION_H

#include <stddef.h>
#include <stdint.h>

typedef struct FavenioConfigurationResponse FavenioConfigurationResponse;

/* Calls are synchronous. The request is UTF-8 JSON with an operation field,
   at most 16 MiB. The response is an owned UTF-8 JSON object. */
FavenioConfigurationResponse *favenio_configuration_call(const uint8_t *request,
                                                          size_t count);
/* A response buffer remains valid until the response is released. */
const uint8_t *favenio_configuration_response_bytes(const FavenioConfigurationResponse *response,
                                                    size_t *count);
void favenio_configuration_response_release(FavenioConfigurationResponse *response);

/* Checks the original UTF-8 JSON, including escaped object names. */
uint8_t favenio_configuration_has_duplicate_keys(const uint8_t *data, size_t count);

#endif
