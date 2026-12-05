#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "rustls.h"

#ifndef RUSTLS_FFI_GRAVIOLA_SHA256
#error "Graviola SHA-256 interface is unavailable"
#endif

static const uint8_t empty_digest[32] = {
    0xe3, 0xb0, 0xc4, 0x42, 0x98, 0xfc, 0x1c, 0x14,
    0x9a, 0xfb, 0xf4, 0xc8, 0x99, 0x6f, 0xb9, 0x24,
    0x27, 0xae, 0x41, 0xe4, 0x64, 0x9b, 0x93, 0x4c,
    0xa4, 0x95, 0x99, 0x1b, 0x78, 0x52, 0xb8, 0x55,
};

static const uint8_t abc_digest[32] = {
    0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea,
    0x41, 0x41, 0x40, 0xde, 0x5d, 0xae, 0x22, 0x23,
    0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c,
    0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad,
};

int main(void)
{
    uint8_t *output = malloc(33);
    uint8_t overlapping[32] = {'a', 'b', 'c'};
    const uint8_t *abc = (const uint8_t *)"abc";
    if (output == NULL)
        return 1;
    if (rustls_graviola_sha256(abc, 3, output, 32) != RUSTLS_RESULT_OK ||
        memcmp(output, abc_digest, 32) != 0)
        return 2;
    memset(output, 0xa5, 33);
    if (rustls_graviola_sha256(abc, 0, output, 33) != RUSTLS_RESULT_OK ||
        memcmp(output, empty_digest, 32) != 0 || output[32] != 0xa5)
        return 3;
    memset(output, 0xa5, 33);
    if (rustls_graviola_sha256(NULL, 0, output, 33) != RUSTLS_RESULT_NULL_PARAMETER ||
        rustls_graviola_sha256(abc, 3, NULL, 33) != RUSTLS_RESULT_NULL_PARAMETER ||
        rustls_graviola_sha256(abc, 3, output, 31) != RUSTLS_RESULT_INSUFFICIENT_SIZE ||
        rustls_graviola_sha256(abc, SIZE_MAX, output, 33) != RUSTLS_RESULT_INVALID_PARAMETER)
        return 4;
    for (size_t i = 0; i < 33; i++) {
        if (output[i] != 0xa5)
            return 5;
    }
    if (rustls_graviola_sha256(overlapping, 3, overlapping, sizeof(overlapping)) != RUSTLS_RESULT_OK ||
        memcmp(overlapping, abc_digest, 32) != 0)
        return 6;
    free(output);
    return 0;
}
