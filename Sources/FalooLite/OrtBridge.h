// A small C layer over the ONNX Runtime C API for the two speech models, so that Swift
// calls plain functions instead of the API's function table.
#ifndef ORT_BRIDGE_H
#define ORT_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

typedef struct OrtBridgeSession OrtBridgeSession;

/// Opens an ONNX model on the CPU with `threads` threads. Returns NULL and writes a message into
/// `error` on failure.
OrtBridgeSession *ortb_open(const char *path, int threads, char *error, size_t error_size);

void ortb_close(OrtBridgeSession *session);

/// Speech recognition: 16 kHz mono samples in (input "audio"), the most likely class of each frame
/// out (from output "log_probs"). Writes at most `capacity` frames into `classes` and the number of
/// classes into `class_count`. Returns the number of frames, or -1 on failure.
int64_t ortb_recognise(OrtBridgeSession *session, const float *audio, int64_t samples,
                       int32_t *classes, int64_t capacity, int64_t *class_count,
                       char *error, size_t error_size);

/// Speech synthesis with MGVoca: token and stress ids in, 24 kHz samples out, in a buffer the caller
/// releases with ortb_free. Returns the number of samples, or -1 on failure.
int64_t ortb_speak(OrtBridgeSession *session, const int64_t *tokens, const int64_t *stress, int64_t count,
                   int64_t voice, float speed, float pitch_shift, float pitch_range,
                   float **audio, char *error, size_t error_size);

void ortb_free(void *pointer);

#endif
