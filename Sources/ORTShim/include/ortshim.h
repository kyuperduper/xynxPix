// Minimal C surface over the ONNX Runtime C++ API, so Swift stays clean and the
// heavy onnxruntime_cxx_api.h never leaks into the Swift module.
#ifndef ORTSHIM_H
#define ORTSHIM_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct ORTSessionImpl* ORTSessionRef;

// Create a session from a model file. Returns NULL on failure (msg filled).
ORTSessionRef ort_session_create(const char* modelPath, char* errBuf, int errCap);
void          ort_session_free(ORTSessionRef s);

// Run the session with a single float32 input tensor of the given shape
// (row-major). Writes up to `outCap` output tensors. For each output i, the
// caller passes a buffer `outBufs[i]` of capacity `outCaps[i]` floats; the shim
// copies min(size, cap) floats and reports the true element count in outCounts[i]
// (so the caller can detect truncation). Returns number of outputs, or -1 on error.
int ort_session_run(ORTSessionRef s,
                    const float* input, const int64_t* inShape, int inRank,
                    float** outBufs, const int* outCaps, int* outCounts, int outCap,
                    char* errBuf, int errCap);

// Introspection.
int ort_session_num_outputs(ORTSessionRef s);

#ifdef __cplusplus
}
#endif
#endif
