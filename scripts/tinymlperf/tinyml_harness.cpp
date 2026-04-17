// tinyml_harness.cpp
// TinyMLPerf inference harness for ChampSim trace generation
// ECE382N SP26 Final Project — cmr4983 & gwl459
//
// Usage:
//   ./tinyml_harness <model.tflite> <benchmark_name> [num_iterations]
//
// benchmark_name: ic | kws | ad
// num_iterations: default 5000 (enough for ~1B instructions for SimPoint)
//
// Build:
//   g++ -O2 -std=c++17 -o tinyml_harness tinyml_harness.cpp \
//       -I/path/to/tensorflow_src \
//       -I/path/to/tflite_build/flatbuffers/include \
//       -L/path/to/tflite_build \
//       -ltensorflow-lite -lpthread -ldl -lm
//
// Single-threaded by design — instrCount in champsim_tracer is a global
// atomic shared across threads; single-threaded ensures correct SimPoint
// instruction counts. Do NOT link with OpenMP or set num_threads > 1.

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <cassert>
#include <chrono>
#include <string>
#include <vector>
#include <random>

// TFLite C API (more stable across versions than C++ API)
#include "tensorflow/lite/c/c_api.h"
#include "tensorflow/lite/c/common.h"

// ---------------------------------------------------------------------------
// Input generation
// Each benchmark gets deterministic pseudo-random inputs matching the model's
// expected input tensor shape and dtype. We use a fixed seed so runs are
// reproducible. The goal is to exercise the inference code path, not produce
// correct outputs, so synthetic inputs are fine for trace generation.
// ---------------------------------------------------------------------------

static void fill_float_tensor(TfLiteTensor* tensor, float lo, float hi, uint32_t seed) {
    std::mt19937 rng(seed);
    std::uniform_real_distribution<float> dist(lo, hi);
    float* data = reinterpret_cast<float*>(TfLiteTensorData(tensor));
    size_t n = TfLiteTensorByteSize(tensor) / sizeof(float);
    for (size_t i = 0; i < n; i++) {
        data[i] = dist(rng);
    }
}

static void fill_int8_tensor(TfLiteTensor* tensor, uint32_t seed) {
    std::mt19937 rng(seed);
    std::uniform_int_distribution<int> dist(-128, 127);
    int8_t* data = reinterpret_cast<int8_t*>(TfLiteTensorData(tensor));
    size_t n = TfLiteTensorByteSize(tensor);
    for (size_t i = 0; i < n; i++) {
        data[i] = static_cast<int8_t>(dist(rng));
    }
}

// ---------------------------------------------------------------------------
// Benchmark-specific input preparation
// IC  (ResNet/CIFAR-10):  input [1, 32, 32, 3]  float32, range [0,1]
// KWS (DS-CNN):           input [1, 49, 10, 1]  float32, range [-3,3] (MFCC)
// AD  (AutoEncoder):      input [1, 640]         float32, range [-1,1] (audio)
// ---------------------------------------------------------------------------

static void prepare_input(TfLiteInterpreter* interp, const std::string& bench,
                          int iteration) {
    TfLiteTensor* input = TfLiteInterpreterGetInputTensor(interp, 0);
    if (!input) {
        fprintf(stderr, "ERROR: could not get input tensor\n");
        exit(1);
    }

    // Use iteration as seed offset so each inference sees slightly different
    // input — prevents the optimizer from collapsing repeated identical calls
    uint32_t seed = 0xDEADBEEF ^ static_cast<uint32_t>(iteration);

    TfLiteType dtype = TfLiteTensorType(input);

    if (dtype == kTfLiteFloat32) {
        if (bench == "ad") {
            fill_float_tensor(input, -1.0f, 1.0f, seed);
        } else if (bench == "kws") {
            fill_float_tensor(input, -3.0f, 3.0f, seed);
        } else {
            // ic and anything else: normalized image pixels
            fill_float_tensor(input, 0.0f, 1.0f, seed);
        }
    } else if (dtype == kTfLiteInt8 || dtype == kTfLiteUInt8) {
        fill_int8_tensor(input, seed);
    } else {
        fprintf(stderr, "WARNING: unhandled input dtype %d, zeroing input\n",
                static_cast<int>(dtype));
    }
}

// ---------------------------------------------------------------------------
// Tensor shape printer (for verification)
// ---------------------------------------------------------------------------

static void print_tensor_info(const char* label, const TfLiteTensor* t) {
    if (!t) { printf("  %s: NULL\n", label); return; }
    printf("  %s: dtype=%d, bytes=%zu, dims=[", label,
           static_cast<int>(TfLiteTensorType(t)),
           TfLiteTensorByteSize(t));
    int ndim = TfLiteTensorNumDims(t);
    for (int i = 0; i < ndim; i++) {
        printf("%d%s", TfLiteTensorDim(t, i), i < ndim-1 ? "," : "");
    }
    printf("]\n");
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

int main(int argc, char** argv) {
    if (argc < 3) {
        fprintf(stderr,
            "Usage: %s <model.tflite> <benchmark: ic|kws|ad> [num_iterations]\n",
            argv[0]);
        return 1;
    }

    const char* model_path = argv[1];
    std::string bench      = argv[2];
    int num_iter           = (argc >= 4) ? atoi(argv[3]) : 5000;

    if (bench != "ic" && bench != "kws" && bench != "ad") {
        fprintf(stderr, "ERROR: benchmark must be one of: ic, kws, ad\n");
        return 1;
    }

    printf("=== TinyMLPerf Inference Harness ===\n");
    printf("  model:      %s\n", model_path);
    printf("  benchmark:  %s\n", bench.c_str());
    printf("  iterations: %d\n", num_iter);
    fflush(stdout);

    // ------------------------------------------------------------------
    // Load model
    // ------------------------------------------------------------------
    TfLiteModel* model = TfLiteModelCreateFromFile(model_path);
    if (!model) {
        fprintf(stderr, "ERROR: failed to load model from %s\n", model_path);
        return 1;
    }

    // ------------------------------------------------------------------
    // Create interpreter options — SINGLE THREAD, no delegates
    // Critical: champsim_tracer uses a global atomic instrCount across
    // threads. Multi-threaded inference would corrupt SimPoint counts.
    // ------------------------------------------------------------------
    TfLiteInterpreterOptions* opts = TfLiteInterpreterOptionsCreate();
    TfLiteInterpreterOptionsSetNumThreads(opts, 1);
    // No GPU, NNAPI, XNNPACK delegates — we want pure CPU scalar execution
    // so the instruction stream is deterministic and traceable

    // ------------------------------------------------------------------
    // Create interpreter and allocate tensors
    // ------------------------------------------------------------------
    TfLiteInterpreter* interp = TfLiteInterpreterCreate(model, opts);
    if (!interp) {
        fprintf(stderr, "ERROR: failed to create interpreter\n");
        return 1;
    }

    if (TfLiteInterpreterAllocateTensors(interp) != kTfLiteOk) {
        fprintf(stderr, "ERROR: AllocateTensors failed\n");
        return 1;
    }

    // ------------------------------------------------------------------
    // Print tensor info for verification
    // ------------------------------------------------------------------
    printf("Input tensors:  %d\n", TfLiteInterpreterGetInputTensorCount(interp));
    printf("Output tensors: %d\n", TfLiteInterpreterGetOutputTensorCount(interp));
    print_tensor_info("input[0]",
        TfLiteInterpreterGetInputTensor(interp, 0));
    print_tensor_info("output[0]",
        TfLiteInterpreterGetOutputTensor(interp, 0));
    fflush(stdout);

    // ------------------------------------------------------------------
    // Warmup — 5 iterations not counted, lets TFLite JIT any lazy init
    // ------------------------------------------------------------------
    printf("Warming up (5 iterations)...\n");
    fflush(stdout);
    for (int i = 0; i < 5; i++) {
        prepare_input(interp, bench, -(i+1));
        if (TfLiteInterpreterInvoke(interp) != kTfLiteOk) {
            fprintf(stderr, "ERROR: warmup inference %d failed\n", i);
            return 1;
        }
    }

    // ------------------------------------------------------------------
    // Main inference loop
    // This is the hot loop that PIN will trace for SimPoint BBVs.
    // Each iteration: fill input → invoke → read output (prevent DCE)
    // ------------------------------------------------------------------
    printf("Running %d inference iterations...\n", num_iter);
    fflush(stdout);

    auto t_start = std::chrono::steady_clock::now();

    // Accumulator to prevent dead code elimination of output reads
    volatile float acc = 0.0f;

    for (int i = 0; i < num_iter; i++) {
        // Prepare input with iteration-varying seed
        prepare_input(interp, bench, i);

        // Run inference
        if (TfLiteInterpreterInvoke(interp) != kTfLiteOk) {
            fprintf(stderr, "ERROR: inference iteration %d failed\n", i);
            return 1;
        }

        // Read one output value to prevent DCE — accumulate into volatile
        const TfLiteTensor* out = TfLiteInterpreterGetOutputTensor(interp, 0);
        if (out && TfLiteTensorByteSize(out) >= sizeof(float)) {
            const float* odata = reinterpret_cast<const float*>(
                TfLiteTensorData(out));
            acc += odata[0];
        }

        // Progress reporting every 500 iterations
        if ((i + 1) % 500 == 0) {
            auto t_now = std::chrono::steady_clock::now();
            double elapsed = std::chrono::duration<double>(t_now - t_start).count();
            double iters_per_sec = (i + 1) / elapsed;
            printf("  [%d/%d] %.1f iter/s, elapsed %.1fs\n",
                   i + 1, num_iter, iters_per_sec, elapsed);
            fflush(stdout);
        }
    }

    auto t_end = std::chrono::steady_clock::now();
    double total = std::chrono::duration<double>(t_end - t_start).count();

    printf("Done. Total time: %.2fs (%.1f iter/s)\n",
           total, num_iter / total);
    printf("Output accumulator (anti-DCE): %f\n", static_cast<float>(acc));

    // ------------------------------------------------------------------
    // Cleanup
    // ------------------------------------------------------------------
    TfLiteInterpreterDelete(interp);
    TfLiteInterpreterOptionsDelete(opts);
    TfLiteModelDelete(model);

    return 0;
}
