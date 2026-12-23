#ifndef VL_CHARACTER_H
#define VL_CHARACTER_H

#include "VoxDSP.h"

typedef struct VLCharacter VLCharacter;

VLCharacter *vl_character_create(double rate);
float vl_character_tick(VLCharacter *s, float x, const VLParams *p);

#endif
