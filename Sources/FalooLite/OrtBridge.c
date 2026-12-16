#include "OrtBridge.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "onnxruntime_c_api.h"

struct OrtBridgeSession {
    OrtSession *session;
};

static const OrtApi *api;
static OrtEnv *environment;
static OrtMemoryInfo *cpu;
static char start_error[256];
static pthread_once_t started = PTHREAD_ONCE_INIT;

static void put_error(char *error, size_t size, const char *message) {
    if (error && size > 0) snprintf(error, size, "%s", message ? message : "unknown error");
}

/// Copies the message of a failed call into `error` and releases the status. Returns 1 on failure.
static int failed(OrtStatus *status, char *error, size_t size) {
    if (!status) return 0;
    put_error(error, size, api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return 1;
}

static void start(void) {
    const OrtApiBase *base = OrtGetApiBase();
    api = base ? base->GetApi(ORT_API_VERSION) : NULL;
    if (!api) {
        snprintf(start_error, sizeof start_error, "ONNX Runtime does not offer API version %d", ORT_API_VERSION);
        return;
    }
    OrtStatus *status = api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "faloo-lite", &environment);
    if (!status) status = api->CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &cpu);
    if (status) {
        snprintf(start_error, sizeof start_error, "%s", api->GetErrorMessage(status));
        api->ReleaseStatus(status);
    }
}

static int ready(char *error, size_t size) {
    pthread_once(&started, start);
    if (api && environment && cpu) return 1;
    put_error(error, size, start_error[0] ? start_error : "ONNX Runtime did not start");
    return 0;
}

OrtBridgeSession *ortb_open(const char *path, int threads, char *error, size_t size) {
    if (!ready(error, size)) return NULL;
    OrtSessionOptions *options = NULL;
    if (failed(api->CreateSessionOptions(&options), error, size)) return NULL;
    OrtSession *session = NULL;
    // No memory arena: what a run allocates goes back to the system afterwards, which keeps the
    // app's footprint low between turns.
    int bad = failed(api->SetIntraOpNumThreads(options, threads), error, size)
           || failed(api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL), error, size)
           || failed(api->DisableCpuMemArena(options), error, size)
           || failed(api->CreateSession(environment, path, options, &session), error, size);
    api->ReleaseSessionOptions(options);
    if (bad) return NULL;
    OrtBridgeSession *result = calloc(1, sizeof *result);
    if (!result) {
        api->ReleaseSession(session);
        put_error(error, size, "out of memory");
        return NULL;
    }
    result->session = session;
    return result;
}

void ortb_close(OrtBridgeSession *session) {
    if (!session) return;
    if (api && session->session) api->ReleaseSession(session->session);
    free(session);
}

void ortb_free(void *pointer) {
    free(pointer);
}

/// Shape of a tensor, up to four dimensions. Returns the rank, or -1 on failure.
static int shape_of(OrtValue *value, int64_t *dims, size_t *elements, char *error, size_t size) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    if (failed(api->GetTensorTypeAndShape(value, &info), error, size)) return -1;
    size_t rank = 0;
    int bad = failed(api->GetDimensionsCount(info, &rank), error, size);
    if (!bad && rank > 4) {
        put_error(error, size, "unexpected tensor rank");
        bad = 1;
    }
    if (!bad) bad = failed(api->GetDimensions(info, dims, rank), error, size);
    if (!bad && elements) bad = failed(api->GetTensorShapeElementCount(info, elements), error, size);
    api->ReleaseTensorTypeAndShapeInfo(info);
    return bad ? -1 : (int)rank;
}

int64_t ortb_recognise(OrtBridgeSession *session, const float *audio, int64_t samples,
                       int32_t *classes, int64_t capacity, int64_t *class_count,
                       char *error, size_t size) {
    if (!ready(error, size)) return -1;
    if (!session || !audio || samples <= 0) {
        put_error(error, size, "no audio to recognise");
        return -1;
    }
    int64_t shape[2] = {1, samples};
    OrtValue *input = NULL;
    OrtValue *output = NULL;
    if (failed(api->CreateTensorWithDataAsOrtValue(cpu, (void *)audio, (size_t)samples * sizeof(float), shape, 2,
                                                   ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &input), error, size)) {
        return -1;
    }
    const char *input_names[] = {"audio"};
    const char *output_names[] = {"log_probs"};
    int64_t frames = -1;
    if (!failed(api->Run(session->session, NULL, input_names, (const OrtValue *const *)&input, 1,
                         output_names, 1, &output), error, size)) {
        int64_t dims[4] = {0};
        const float *data = NULL;
        if (shape_of(output, dims, NULL, error, size) == 3
            && !failed(api->GetTensorMutableData(output, (void **)&data), error, size)) {
            int64_t width = dims[2];
            frames = dims[1] < capacity ? dims[1] : capacity;
            for (int64_t t = 0; t < frames; t++) {
                const float *row = data + t * width;
                int32_t best = 0;
                for (int64_t k = 1; k < width; k++) {
                    if (row[k] > row[best]) best = (int32_t)k;
                }
                classes[t] = best;
            }
            *class_count = width;
        } else if (frames < 0 && error && error[0] == 0) {
            put_error(error, size, "the recogniser's output has an unexpected shape");
        }
    }
    if (output) api->ReleaseValue(output);
    api->ReleaseValue(input);
    return frames;
}

int64_t ortb_speak(OrtBridgeSession *session, const int64_t *tokens, const int64_t *stress, int64_t count,
                   int64_t voice, float speed, float pitch_shift, float pitch_range,
                   float **audio, char *error, size_t size) {
    *audio = NULL;
    if (!ready(error, size)) return -1;
    if (!session || !tokens || !stress || count <= 0) {
        put_error(error, size, "nothing to say");
        return -1;
    }
    int64_t sequence[2] = {1, count};
    int64_t single[1] = {1};
    int64_t voice_value = voice;
    float speed_value = speed;
    float shift_value = pitch_shift;
    float range_value = pitch_range;
    OrtValue *inputs[6] = {NULL};
    OrtValue *output = NULL;
    size_t sequence_bytes = (size_t)count * sizeof(int64_t);
    int bad =
        failed(api->CreateTensorWithDataAsOrtValue(cpu, (void *)tokens, sequence_bytes, sequence, 2,
                                                   ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[0]), error, size)
        || failed(api->CreateTensorWithDataAsOrtValue(cpu, (void *)stress, sequence_bytes, sequence, 2,
                                                      ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[1]), error, size)
        || failed(api->CreateTensorWithDataAsOrtValue(cpu, &voice_value, sizeof voice_value, single, 1,
                                                      ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[2]), error, size)
        || failed(api->CreateTensorWithDataAsOrtValue(cpu, &speed_value, sizeof speed_value, single, 1,
                                                      ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[3]), error, size)
        || failed(api->CreateTensorWithDataAsOrtValue(cpu, &shift_value, sizeof shift_value, single, 1,
                                                      ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[4]), error, size)
        || failed(api->CreateTensorWithDataAsOrtValue(cpu, &range_value, sizeof range_value, single, 1,
                                                      ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[5]), error, size);
    int64_t samples = -1;
    if (!bad) {
        const char *input_names[] = {"tokens", "stress", "voice", "speed", "pitch_shift", "pitch_range"};
        const char *output_names[] = {"audio"};
        if (!failed(api->Run(session->session, NULL, input_names, (const OrtValue *const *)inputs, 6,
                             output_names, 1, &output), error, size)) {
            int64_t dims[4] = {0};
            size_t elements = 0;
            const float *data = NULL;
            if (shape_of(output, dims, &elements, error, size) >= 1
                && !failed(api->GetTensorMutableData(output, (void **)&data), error, size)) {
                float *copy = malloc(elements > 0 ? elements * sizeof(float) : sizeof(float));
                if (copy) {
                    if (elements > 0) memcpy(copy, data, elements * sizeof(float));
                    *audio = copy;
                    samples = (int64_t)elements;
                } else {
                    put_error(error, size, "out of memory");
                }
            }
        }
    }
    if (output) api->ReleaseValue(output);
    for (int i = 0; i < 6; i++) {
        if (inputs[i]) api->ReleaseValue(inputs[i]);
    }
    return samples;
}
