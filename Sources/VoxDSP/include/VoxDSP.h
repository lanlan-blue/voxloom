#ifndef VOX_DSP_H
#define VOX_DSP_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VLProcessor VLProcessor;

// Values are normalized to [0, 1] unless specified otherwise.
typedef struct {
    float pitch;  // semitones, [-12, 12]
    float tone;   // dark to bright, [-1, 1]
    float robot;
    float radio;
    float reverb;
    float echo;
    float drive;
    float mix;    // 0 = dry voice, 1 = processed voice
    float gain;   // master amplitude, [0, 2], 1 = unity, 0 = mute source + output
    float gate;   // 0 = disabled
    float formant; // vocal tract shift, [-6, 6] semitones relative to pitched voice
    float nasal;   // forward, pinched resonance
    float breath;  // envelope-shaped air
    float growl;   // gravel and subharmonic
    float wobble;  // pitch animation
    float tail;    // syllable release pitch bend, [-1, 1] down to up
    float referenceHz; // nominal input pitch before the manual shift, 0 disables
    float adapt;       // strength of long-term pitch correction
} VLParams;

// Allocate once, outside the render thread. Returns NULL on failure or
// for an invalid sample rate (valid range: 8000 to 768000 Hz).
// A processor belongs to one stream. Serialize all calls on the same instance.
VLProcessor *vl_create(double sampleRate);
void vl_destroy(VLProcessor *processor);

// Mono float PCM. In-place is supported. NULL input feeds silence for tails/pads.
// Gate precedes the dry/wet split. Soundboard is mixed before gain and limiting.
void vl_process(VLProcessor *processor, const float *input, float *output,
                int count, VLParams params);

// On the audio thread, before processing. Different pads can overlap.
// 0 Chime, 1 Level Up, 2 Laser, 3 Rimshot, 4 Bubbles, 5 Womp.
void vl_trigger(VLProcessor *processor, int index);

#ifdef __cplusplus
}
#endif
#endif
