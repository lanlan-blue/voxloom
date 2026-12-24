#pragma once
#include <algorithm>
#include <cmath>
#include <vector>

namespace voxloom {
// All indices here are on the model's 16 kHz clock.
constexpr int overlap = 160;
constexpr int radius = 88;

// Choose the phase of the incoming chunk, never the number of samples
// returned to the host. Search from the nominal position on every chunk
// so a long conversation cannot drift. The caller supplies both margins.
inline int join(const float *previous, float *incoming) {
    float best = -2, correlation = 0;
    int shift = 0;
    for (int d = -radius; d <= radius; ++d) {
        float dot = 0, a = 0, b = 0;
        for (int i = 0; i < overlap; ++i) {
            float x = previous[i], y = incoming[i+d];
            dot += x*y;
            a += x*x;
            b += y*y;
        }
        float r = dot / std::sqrt(a*b + 1e-16f);
        float score = r - .16f * std::abs(d) / radius;
        if (score > best) { shift = d; correlation = r; best = score; }
    }
    // A linear crossfade loses power for unrelated phases. Normalize by
    // predicted power, capping the boost on anti-correlated consonants.
    correlation = std::clamp(correlation, -.3f, 1.f);
    incoming += shift;
    for (int i = 0; i < overlap; ++i) {
        float t = float(i) / (overlap - 1);
        float power = 1 - 2*t*(1-t)*(1-correlation);
        incoming[i] = (previous[i]*(1-t) + incoming[i]*t) / std::sqrt(power);
    }
    return shift;
}

// A single input click used to open the model output for 160 ms. Follow
// the local input RMS instead. The symmetric 40 ms window fits inside
// existing lookahead. It does not affect capture timing or model state.
class SpeechEnvelope {
    static constexpr int half = 320;
    std::vector<float> levels;
    float gain = 0, power = 0;
public:
    explicit SpeechEnvelope(int delay) : levels(delay + half) {}

    // Save source PCM before the encoder reuses its overlapping frame.
    void push(const float *samples, int count) {
        levels.insert(levels.end(), samples, samples+count);
    }

    void apply(float *samples, int count) {
        double energy = 0;
        for (int i = 0; i < 2*half; ++i) energy += double(levels[i])*levels[i];
        for (int i = 0; i < count; ++i) {
            float rms = std::sqrt(std::max(0., energy) / (2*half));
            float y = samples[i];
            power += .008f * (y*y - power);
            // Bound quiet-region amplification, leaving normal speech
            // headroom. Reduce gain faster than it recovers.
            float cap = (.85f + 460*rms) * rms;
            float ceiling = cap / std::sqrt(std::max(0.f, power) + 1e-10f);
            float target = std::min(std::clamp((rms-.00012f)*1000.f, 0.f, 1.f), ceiling);
            gain += (target-gain) * (target > gain ? .012f : .047f);
            samples[i] *= gain;
            float head = levels[i+2*half], tail = levels[i];
            energy += double(head)*head - double(tail)*tail;
        }
        levels.erase(levels.begin(), levels.begin()+count);
    }
};
} // namespace voxloom
