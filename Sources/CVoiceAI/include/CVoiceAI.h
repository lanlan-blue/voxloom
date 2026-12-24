#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct VLNeural VLNeural;
// Non-real-time only. Errors are returned in the caller's 512-byte UTF-8 buffer.
int vlai_embed(const char *runtime, const char *encoder, const float *pcm16k, int count,
               float *embedding256, char *error);
VLNeural *vlai_open(const char *runtime, const char *models, int blockFrames,
                    const float *embedding256, char *error);
int vlai_process(VLNeural *, const float *input, float *output, char *error);
int vlai_delay(const VLNeural *);
void vlai_close(VLNeural *);
#ifdef __cplusplus
}
#endif
