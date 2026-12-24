// Streaming inference for kiarina/MeanVC2-ONNX. Adapted from ASLP-lab/MeanVC2
// and kiarina's tool/onnx_stream.py (Apache-2.0, see NOTICE). C++ port with
// 40 ms I/O, staggered synthesis, bounded lookahead, silence and rate handling.
#include "CVoiceAI.h"
#include "Continuity.h"
#define ORT_API_MANUAL_INIT
#include "vendor/onnxruntime_cxx_api.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <dlfcn.h>
#include <memory>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
using Buffer = std::vector<float>;
constexpr int hop = 640, fft = 400, stride = 160;
constexpr int memorySize = 32 * 256;
// ASR ticks 5, 9 and 13 provide 100 + 120 + 120 ms of PCM. At the end
// of tick 16 we need 640 ms. The same shortage recurs every 12 ticks.
// Preload exactly 300 ms, without rounding up to a whole 40 ms block.
// With ASR80, the first DiT40 chunk gives 20 ms at tick 3; tick 4
// cannot decode again yet. This needs 160 - 20 = 140 ms of padding.
constexpr int qualityPadding = 30 * stride, callPadding = 14 * stride;
constexpr double pi = 3.14159265358979323846;

void check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}
Ort::Env &environment(const char *path) {
    // The application supplies the absolute path to its own signed dylib.
    static Ort::Env env = [path] {
        void *lib = dlopen(path, RTLD_LOCAL | RTLD_NOW);
        check(lib != nullptr, "无法加载应用内的 ONNX Runtime。");
        auto get = reinterpret_cast<decltype(&OrtGetApiBase)>(dlsym(lib, "OrtGetApiBase"));
        check(get != nullptr, "无法读取 ONNX Runtime 接口。");
        const auto *api = get()->GetApi(ORT_API_VERSION);
        check(api != nullptr, "ONNX Runtime 版本不兼容。");
        Ort::InitApi(api);
        return Ort::Env(ORT_LOGGING_LEVEL_ERROR, "VoxLoom");
    }();
    return env;
}
Ort::SessionOptions options() {
    Ort::SessionOptions o;
    o.SetIntraOpNumThreads(2);
    o.SetInterOpNumThreads(1);
    o.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    o.AddConfigEntry("session.intra_op.allow_spinning", "0");
    return o;
}

// Model files are pinned by the build. Check dimensions again at graph boundaries
// to keep errors in a damaged installation out of the audio stream.
struct Graph {
    Ort::Session session;
    Ort::MemoryInfo cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::vector<Ort::AllocatedStringPtr> names;
    std::vector<const char *> in, out;
    std::vector<Ort::Value> inputs;
    Graph(Ort::Env &env, const std::string &file) : session(env, file.c_str(), options()) {
        Ort::AllocatorWithDefaultOptions allocator;
        for (size_t i = 0; i < session.GetInputCount(); i++) {
            names.emplace_back(session.GetInputNameAllocated(i, allocator));
            in.push_back(names.back().get());
        }
        for (size_t i = 0; i < session.GetOutputCount(); i++) {
            names.emplace_back(session.GetOutputNameAllocated(i, allocator));
            out.push_back(names.back().get());
        }
    }
    void add(float *data, std::initializer_list<int64_t> shape) {
        size_t size = 1;
        for (auto n : shape) size *= n;
        static float empty = 0;
        inputs.emplace_back(Ort::Value::CreateTensor<float>(cpu, size ? data : &empty,
                            size, shape.begin(), shape.size()));
    }
    void scalar(int64_t &x) {
        inputs.emplace_back(Ort::Value::CreateTensor<int64_t>(cpu, &x, 1, nullptr, 0));
    }
    std::vector<Buffer> run() {
        check(in.size() == inputs.size(), "模型输入数量有误。");
        auto results = session.Run(Ort::RunOptions{nullptr}, in.data(), inputs.data(), inputs.size(),
                                    out.data(), out.size());
        inputs.clear();
        std::vector<Buffer> buffers;
        for (auto &v : results) {
            const auto *x = v.GetTensorData<float>();
            const auto n = v.GetTensorTypeAndShapeInfo().GetElementCount();
            check(n && n < 1000000, "模型输出维度有误。");
            buffers.emplace_back(x, x + n);
        }
        return buffers;
    }
};

// Precomputed causal polyphase filters, one complete 40 ms period per call.
// In particular, conversion between 44.1 kHz and 16 kHz never drops samples.
struct Rate {
    int source, target, radius;
    std::vector<int> base;
    Buffer coeff, history;
    Rate(int a, int b) : source(a), target(b), radius(int(std::ceil(12.0 * std::max(1., double(a)/b)))),
                          base(b), coeff(b*2*radius), history(2*radius + a) {
        double cutoff = std::min(1., double(b)/a) * .94;
        for (int i=0; i<b; ++i) {
            const double t = double(i)*a/b;
            base[i] = int(t) + 1;
            auto *k = coeff.data() + i*2*radius;
            double sum = 0;
            for (int j=0; j<2*radius; ++j) {
                double x = base[i] + j - radius - t, z = pi * cutoff * x;
                k[j] = float((std::abs(z)<1e-10 ? 1 : std::sin(z)/z) *
                    (.42 + .5 * std::cos(pi*x/radius) + .08 * std::cos(2*pi*x/radius)));
                sum += k[j];
            }
            for (int j=0; j<2*radius; ++j) k[j] /= sum;
        }
    }
    void run(const float *src, float *dst) {
        std::copy_n(src, source, history.data() + 2*radius);
        for (int i=0; i<target; ++i) {
            auto *k = coeff.data() + i*2*radius;
            auto *x = history.data() + base[i];
            float y = 0;
            for (int j=0; j<2*radius; ++j) y += k[j]*x[j];
            dst[i] = y;
        }
        std::copy_n(history.data() + source, 2*radius, history.data());
    }
};
void append(Buffer &a, const Buffer &b) { a.insert(a.end(), b.begin(), b.end()); }
void consume(Buffer &a, size_t n) {
    check(n <= a.size(), "AI 流缓冲不足。");
    a.erase(a.begin(), a.begin()+n);
}
void validate(const float *v) {
    check(v != nullptr, "缺少音色特征。");
    double energy = 0;
    for (int i=0; i<256; ++i) energy += v[i]*v[i];
    check(energy > 0.0001 && energy < 10000, "音色特征无效，请重新导入清晰的说话声。");
}
} // namespace

int vlai_valid_memory(const float *memory, int count) {
    if (!memory || count != 2 * memorySize) return 0;
    // Check K and V independently. Both should be finite, nonconstant
    // layer-normalized features. Allow ample headroom for fine-tuning.
    for (int start : {0, memorySize}) {
        double sum = 0, energy = 0;
        for (int i=0; i<memorySize; ++i) {
            double x = memory[start + i];
            if (!std::isfinite(x) || std::abs(x) > 16) return 0;
            sum += x;
            energy += x*x;
        }
        double mean = sum / memorySize, power = energy / memorySize;
        if (power > 16 || power - mean*mean < 0.0001) return 0;
    }
    return 1;
}

struct VLNeural {
    const int preroll, chunk, step;
    Rate down, up;
    Graph feature, asr, memory, flow, vocoder;
    Buffer speaker, keys, values;
    Buffer samples = Buffer(240 + hop), frames = Buffer(4*fft), fb;
    Buffer attention, cnn = Buffer(6*256*8), prev, content;
    int64_t offset, context, position = 0;
    std::array<Buffer,8> kv;
    Buffer noiseTail, melTail, waveTail, audio = Buffer(preroll);
    std::mt19937 rng{32719};
    std::normal_distribution<float> gaussian;
    voxloom::SpeechEnvelope envelope{preroll + fft - stride};

    VLNeural(Ort::Env &env, const std::string &root, int block, const float *target, bool call,
             const float *tuned)
        : preroll(call ? callPadding : qualityPadding), chunk(call ? 4 : 12), step(call ? 8 : 16),
          down(block,hop), up(hop,block), feature(env,root+"/fbank.onnx"),
          asr(env,root+(call ? "/asr80.int8.onnx" : "/asr.int8.onnx")),
          memory(env,root+(call ? "/gtm40.onnx" : "/gtm.onnx")),
          flow(env,root+(call ? "/dit40.int8.onnx" : "/dit.int8.onnx")),
          vocoder(env,root+"/vocos.int8.onnx"),
          attention(6*4*(step/2)*128), offset(step/2), context(step/2) {
        retarget(target, tuned);
    }

    void retarget(const float *target, const float *tuned = nullptr) {
        validate(target);
        Buffer next(target, target+256);
        std::vector<Buffer> m;
        if (tuned) {
            check(vlai_valid_memory(tuned, 2 * memorySize), "微调音卡的音色记忆无效。");
            m.emplace_back(tuned, tuned + memorySize);
            m.emplace_back(tuned + memorySize, tuned + 2 * memorySize);
        } else {
            memory.add(next.data(), {1,256});
            m = memory.run();
            check(m.size()==2 && m[0].size()==memorySize && m[1].size()==memorySize,
                  "音色记忆维度有误。");
        }
        // Commit the complete identity only after all three buffers are ready.
        speaker.swap(next);
        keys.swap(m[0]); values.swap(m[1]);
        // Drop only speaker-conditioned attention. The ASR, waveform overlap,
        // output queue and gate share a continuous sample clock across switches.
        for (auto &k : kv) k.clear();
        position = 0;
    }

    void encode() {
        for (int i=0; i<4; ++i)
            for (int j=0; j<fft; ++j) frames[i*fft+j] = samples[i*stride+j]*32768;
        std::copy_n(samples.data()+hop,240,samples.data());
        feature.add(frames.data(), {4,fft});
        auto f = feature.run();
        check(f.at(0).size()==320, "声学特征维度有误。");
        append(fb,f[0]);
        if (fb.size() < size_t(step+3)*80) return;
        if (offset >= 4000) offset = context;
        asr.add(fb.data(), {1,step+3,80});
        asr.scalar(offset); asr.scalar(context);
        asr.add(attention.data(), {6,4,context,128});
        asr.add(cnn.data(), {6,1,256,8});
        auto bn = asr.run();
        check(bn.size()==3 && bn[0].size()==size_t(step/4)*256 && bn[1].size()==attention.size()
              && bn[2].size()==cnn.size(), "语音编码器维度有误。");
        attention.swap(bn[1]); cnn.swap(bn[2]); offset+=step/4;
        consume(fb,step*80);
        append(prev,bn[0]);
        // Interpolate the 2 or 4 new content frames, including the previous boundary.
        int last = int(prev.size()/256)-1;
        for (int i=1; i<=step; ++i) {
            float p = float(i*last)/step;
            int a = std::min(int(p),last-1)*256;
            float w = p-a/256;
            for (int j=0; j<256; ++j)
                content.push_back((1-w)*prev[a+j]+w*prev[a+j+256]);
        }
        consume(prev,prev.size()-256);
    }

    void synthesize() {
        if (position >= 4000) {
            position = 0;
            for (auto &k : kv) k.clear();
        }
        const int window = chunk + 4;
        Buffer x(window*80);
        for (auto &n : x) n = gaussian(rng);
        std::copy(noiseTail.begin(),noiseTail.end(),x.begin());
        noiseTail.assign(x.end()-4*80,x.end());
        constexpr int steps = 3;
        for (int i=0; i<steps; ++i) {
            float t = 1 - float(i)/steps, r = std::max(0.f, t-1.f/steps);
            flow.add(x.data(),{1,window,80}); flow.add(&t,{1}); flow.add(&r,{1});
            flow.add(content.data(),{1,window,256});
            flow.add(speaker.data(),{1,256});
            flow.add(keys.data(),{1,32,256}); flow.add(values.data(),{1,32,256});
            flow.scalar(position);
            for (auto &k : kv) flow.add(k.data(),{1,2,int64_t(k.size()/128),64});
            auto next = flow.run();
            check(next.size()==9 && next[0].size()==x.size(), "音色生成器维度有误。");
            for (size_t j=0; j<x.size(); ++j) x[j] -= next[0][j]/steps;
            if (i+1==steps) for (size_t j=0; j<kv.size(); ++j) {
                check(next[j+1].size()%128==0, "音色上下文维度有误。");
                kv[j].swap(next[j+1]);
            }
        }
        position+=chunk;
        consume(content,chunk*256);
        // Give Vocos up to 80 ms of committed history and 20 ms of
        // already decoded lookahead. Never cache the speculative frames.
        constexpr int left = 8, right = 2;
        static_assert(stride == voxloom::overlap && voxloom::radius < stride);
        int history = int(melTail.size()/80);
        int n = history + chunk + right;
        int retain = std::min(history + chunk, left);
        Buffer mel(80*n), cache(80*retain);
        for (int k=0; k<80; ++k) {
            auto row = mel.begin() + k*n;
            std::copy_n(melTail.begin() + k*history, history, row);
            for (int i=0; i<chunk+right; ++i) row[history+i] = .5f*(1+x[i*80+k]);
            std::copy_n(row+history+chunk-retain, retain, cache.begin()+k*retain);
        }
        melTail.swap(cache);
        vocoder.add(mel.data(), {1,80,n});
        auto parts = vocoder.run();
        auto &wave = parts.at(0);
        check(wave.size()==size_t(n-1)*stride, "声码器长度有误。");

        // Vocos drops one frame, and one frame is saved for overlap.
        // After the first block, even the shorter model has >=4 past
        // frames and two future frames, enough for both search margins.
        auto start = wave.begin() + std::max(0,history-2)*stride;
        auto end = wave.begin() + (history+chunk-2)*stride;
        if (!waveTail.empty()) {
            int shift = voxloom::join(waveTail.data(), &*start);
            start += shift;
            end += shift;
        }
        waveTail.assign(end, end+stride);
        audio.insert(audio.end(), start, end);
    }

    void process(const float *input, float *output) {
        down.run(input,samples.data()+240);
        envelope.push(samples.data()+240, hop);
        encode();
        // A 160 ms encoder produces four 120 ms decoder windows every
        // three runs. Carry the extra window to the next 40 ms worker tick.
        if (content.size()>=size_t(chunk+4)*256) synthesize();
        check(audio.size()>=hop && audio.size()<12*hop, "流式输出不同步。");
        envelope.apply(audio.data(), hop);
        up.run(audio.data(),output);
        consume(audio,hop);
        for (int i=0;i<up.target;++i) {
            check(std::isfinite(output[i]), "模型输出异常。");
            output[i] = std::clamp(output[i],-1.f,1.f);
        }
    }
};

#define VL_CATCH(fail) catch (const std::exception &e) { \
    snprintf(error,512,"%s",e.what()); return fail; \
} catch (...) { snprintf(error,512,"AI inference failed"); return fail; }

int vlai_embed(const char *runtime, const char *encoder, const float *pcm, int count,
               float *embedding, char *error) {
    try {
        check(count>=32000 && count<=160000, "请选择 2 至 10 秒的参考音频。");
        Graph s(environment(runtime),encoder);
        Buffer input(pcm,pcm+count);
        s.add(input.data(),{1,count});
        auto result = s.run();
        check(result.at(0).size()==256, "音色特征维度有误。");
        validate(result[0].data());
        std::copy_n(result[0].data(),256,embedding);
        return 1;
    } VL_CATCH(0)
}
VLNeural *vlai_open(const char *runtime, const char *dir, int block, const float *embedding, char *error) {
    return vlai_open_mode(runtime,dir,block,embedding,120,error);
}
VLNeural *vlai_open_mode(const char *runtime, const char *dir, int block, const float *embedding,
                         int chunkMs, char *error) {
    return vlai_open_with_memory(runtime,dir,block,embedding,chunkMs,nullptr,error);
}
VLNeural *vlai_open_with_memory(const char *runtime, const char *dir, int block, const float *embedding,
                                int chunkMs, const float *tuned, char *error) {
    try {
        check(chunkMs==40 || chunkMs==120, "不支持的 AI 模式。");
        check(block>=320 && block<=7680, "AI 模式支持 8–192 kHz 采样率。");
        validate(embedding);
        return new VLNeural(environment(runtime),dir,block,embedding,chunkMs==40,tuned);
    } VL_CATCH(nullptr)
}
int vlai_retarget(VLNeural *s, const float *target, char *error) {
    try { s->retarget(target); return 1; } VL_CATCH(0)
}
int vlai_retarget_tuned(VLNeural *s, const float *target, const float *tuned, char *error) {
    try {
        check(tuned != nullptr, "缺少微调音卡的音色记忆。");
        s->retarget(target,tuned);
        return 1;
    } VL_CATCH(0)
}
int vlai_process(VLNeural *s, const float *input, float *output, char *error) {
    try { s->process(input,output); return 1; } VL_CATCH(0)
}
int vlai_delay(const VLNeural *s) {
    return int(std::round((s->preroll+240+s->up.radius)*double(s->up.target)/hop)) + s->down.radius;
}
void vlai_close(VLNeural *s) { delete s; }
