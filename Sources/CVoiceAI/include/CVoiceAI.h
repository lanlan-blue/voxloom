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
// 40 ms uses the ASR80 + DiT40 set, 120 ms the ASR160 + DiT120 set.
VLNeural *vlai_open_mode(const char *runtime, const char *models, int blockFrames,
                         const float *embedding256, int chunkMs, char *error);
// Mode-specific absolute GTM output, 32x256 keys followed by 32x256 values.
// The caller owns the buffer. Passing NULL at open selects the stock GTM.
int vlai_valid_memory(const float *memory, int count);
VLNeural *vlai_open_with_memory(const char *runtime, const char *models, int blockFrames,
                                const float *embedding256, int chunkMs,
                                const float *memory16384, char *error);
// Called on the inference worker between process() calls. Keeps source history.
int vlai_retarget(VLNeural *, const float *embedding256, char *error);
int vlai_retarget_tuned(VLNeural *, const float *embedding256, const float *memory16384, char *error);
int vlai_process(VLNeural *, const float *input, float *output, char *error);
int vlai_delay(const VLNeural *);
void vlai_close(VLNeural *);
#ifdef __cplusplus
}
#endif
