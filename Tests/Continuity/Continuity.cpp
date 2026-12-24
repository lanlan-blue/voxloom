#include "Continuity.h"
#include <array>
#include <cassert>
#include <cstdio>
#include <numeric>

using namespace voxloom;

int main() {
    std::array<float, overlap> tail{};
    std::array<float, overlap + 2*radius> storage{};
    auto start = storage.data() + radius;
    // No DC or energy should be introduced when both sides are silent.
    assert(join(tail.data(), start) == 0);
    for (auto x : storage) assert(x == 0);

    // Deterministic nonperiodic payload. Check the full shift range, both
    // endpoints and the preservation of a perfectly correlated signal.
    unsigned state = 23;
    for (float &x : tail) {
        state = 1664525u * state + 1013904223u;
        x = float(state >> 16) / 65536.f - .5f;
    }
    for (int offset : {-radius, -19, 0, 23, radius}) {
        storage.fill(0);
        std::copy(tail.begin(), tail.end(), start + offset);
        assert(join(tail.data(), start) == offset);
        for (int i = 0; i < overlap; ++i) assert(std::abs(start[offset+i]-tail[i]) < 1e-5f);
    }

    // Orthogonal signals with equal RMS should not lose 3 dB at midpoint.
    tail.fill(.2f);
    for (size_t i = 0; i < storage.size(); ++i) storage[i] = i % 2 ? -.2f : .2f;
    assert(join(tail.data(), start) == 0);
    float p = std::inner_product(start+70, start+90, start+70, 0.f)/20;
    assert(std::abs(p - .04f) < .002f);

    // An over-loud model response should decay during quiet input, even
    // with an isolated peak in each block. No real microphone is needed.
    for (int delay : {2480, 5040}) {
        SpeechEnvelope gate(delay);
        std::array<float,640> input{}, output{};
        for (int n=0; n<60; ++n) {
            bool speaking = n>=20 && n<40;
            input.fill(speaking ? .07f : .0002f);
            if (!speaking) input[100] = .004f;
            output.fill(.12f);
            gate.push(input.data(), 640);
            gate.apply(output.data(), 640);
            for (float x : output) {
                assert(std::isfinite(x));
                if ((n>=12 && n<20) || n>=52) assert(std::abs(x) < .001f);
                if (n>=32 && n<40) assert(x > .119f);
            }
        }
    }
    std::puts("PASS  Neural audio | phase alignment, overlap level, quiet input and recovery");
}
