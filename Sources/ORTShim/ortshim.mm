// ONNX Runtime C++ API wrapper. Compiled as C++ (no Objective-C needed).
#include "ortshim.h"
#include "onnxruntime_cxx_api.h"
#include <vector>
#include <string>
#include <cstring>
#include <cstdio>

struct ORTSessionImpl {
    Ort::Env env;
    Ort::Session session;
    Ort::AllocatorWithDefaultOptions alloc;
    std::vector<std::string> inNames, outNames;
    ORTSessionImpl(const char* path, const Ort::SessionOptions& opt)
        : env(ORT_LOGGING_LEVEL_ERROR, "xynxpix"),
          session(env, path, opt) {
        size_t ni = session.GetInputCount(), no = session.GetOutputCount();
        for (size_t i = 0; i < ni; i++) {
            auto n = session.GetInputNameAllocated(i, alloc);
            inNames.emplace_back(n.get());
        }
        for (size_t i = 0; i < no; i++) {
            auto n = session.GetOutputNameAllocated(i, alloc);
            outNames.emplace_back(n.get());
        }
    }
};

static void setErr(char* buf, int cap, const char* msg) {
    if (buf && cap > 0) { std::snprintf(buf, cap, "%s", msg); }
}

extern "C" ORTSessionRef ort_session_create(const char* modelPath, char* errBuf, int errCap) {
    try {
        Ort::SessionOptions opt;
        opt.SetIntraOpNumThreads(0);
        opt.SetGraphOptimizationLevel(ORT_ENABLE_ALL);
        return new ORTSessionImpl(modelPath, opt);
    } catch (const std::exception& e) {
        setErr(errBuf, errCap, e.what());
        return nullptr;
    }
}

extern "C" void ort_session_free(ORTSessionRef s) { delete s; }

extern "C" int ort_session_num_outputs(ORTSessionRef s) {
    return s ? (int)s->outNames.size() : -1;
}

extern "C" int ort_session_run(ORTSessionRef s,
        const float* input, const int64_t* inShape, int inRank,
        float** outBufs, const int* outCaps, int* outCounts, int outCap,
        char* errBuf, int errCap) {
    if (!s) { setErr(errBuf, errCap, "null session"); return -1; }
    try {
        int64_t n = 1;
        for (int i = 0; i < inRank; i++) n *= inShape[i];
        auto meminfo = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        Ort::Value inVal = Ort::Value::CreateTensor<float>(
            meminfo, const_cast<float*>(input), (size_t)n, inShape, (size_t)inRank);

        std::vector<const char*> inN, outN;
        for (auto& x : s->inNames) inN.push_back(x.c_str());
        for (auto& x : s->outNames) outN.push_back(x.c_str());

        auto outputs = s->session.Run(Ort::RunOptions{nullptr},
            inN.data(), &inVal, 1, outN.data(), outN.size());

        int count = (int)outputs.size();
        int lim = count < outCap ? count : outCap;
        for (int i = 0; i < lim; i++) {
            auto info = outputs[i].GetTensorTypeAndShapeInfo();
            size_t elems = info.GetElementCount();
            outCounts[i] = (int)elems;
            const float* src = outputs[i].GetTensorData<float>();
            size_t copy = elems < (size_t)outCaps[i] ? elems : (size_t)outCaps[i];
            std::memcpy(outBufs[i], src, copy * sizeof(float));
        }
        return count;
    } catch (const std::exception& e) {
        setErr(errBuf, errCap, e.what());
        return -1;
    }
}
