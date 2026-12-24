#ifndef VL_PITCH_H
#define VL_PITCH_H

typedef struct VLPitch VLPitch;

VLPitch *vl_pitch_create(double rate);
void vl_pitch_prepare(VLPitch *s, float semitones, float wobble, float tail);
float vl_pitch_tick(VLPitch *s, float sample);

#endif
