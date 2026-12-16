// End-to-end check of OrtBridge.c with the real speech models, run on the build machine (macOS).
// The voice says the first test sentence; the audio is resampled to 16 kHz and the recogniser
// writes it down; the check passes if the transcript is close to the sentence.
//
//   speech_check mgvoca.onnx model.int8.onnx labels.txt speech-case.txt
//
// speech-case.txt (written by Tests/MalagasyText) holds the token ids, the stress ids and the text.
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "OrtBridge.h"

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000.0 + t.tv_nsec / 1e6;
}

static int read_line(FILE *file, char *buffer, size_t size) {
    if (!fgets(buffer, (int)size, file)) return 0;
    buffer[strcspn(buffer, "\n")] = 0;
    return 1;
}

static int64_t parse_ids(char *line, int64_t *out, int64_t capacity) {
    int64_t count = 0;
    for (char *part = strtok(line, " "); part && count < capacity; part = strtok(NULL, " ")) out[count++] = atoll(part);
    return count;
}

/// Lower case ASCII letters and single spaces only: enough for a rough comparison.
static void simplify(const char *in, char *out, size_t size) {
    size_t n = 0;
    int space = 1;
    for (const unsigned char *p = (const unsigned char *)in; *p && n + 1 < size; p++) {
        if (isalpha(*p)) {
            out[n++] = (char)tolower(*p);
            space = 0;
        } else if (!space) {
            out[n++] = ' ';
            space = 1;
        }
    }
    while (n > 0 && out[n - 1] == ' ') n--;
    out[n] = 0;
}

static size_t distance(const char *a, const char *b) {
    size_t la = strlen(a), lb = strlen(b);
    size_t *row = malloc((lb + 1) * sizeof *row);
    for (size_t j = 0; j <= lb; j++) row[j] = j;
    for (size_t i = 1; i <= la; i++) {
        size_t diagonal = row[0];
        row[0] = i;
        for (size_t j = 1; j <= lb; j++) {
            size_t up = row[j];
            size_t best = diagonal + (a[i - 1] != b[j - 1]);
            if (up + 1 < best) best = up + 1;
            if (row[j - 1] + 1 < best) best = row[j - 1] + 1;
            row[j] = best;
            diagonal = up;
        }
    }
    size_t result = row[lb];
    free(row);
    return result;
}

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "usage: speech_check voice.onnx recogniser.onnx labels.txt speech-case.txt\n");
        return 2;
    }
    char error[512] = {0};

    static char labels[64][16];
    int label_count = 0;
    FILE *label_file = fopen(argv[3], "r");
    if (!label_file) { perror(argv[3]); return 1; }
    char line[8192];
    while (label_count < 64 && fgets(line, sizeof line, label_file)) {
        line[strcspn(line, "\n")] = 0;
        snprintf(labels[label_count++], sizeof labels[0], "%s", line);
    }
    fclose(label_file);

    FILE *case_file = fopen(argv[4], "r");
    if (!case_file) { perror(argv[4]); return 1; }
    static int64_t tokens[1024], stress[1024];
    char text[8192];
    if (!read_line(case_file, line, sizeof line)) return 1;
    int64_t count = parse_ids(line, tokens, 1024);
    if (!read_line(case_file, line, sizeof line)) return 1;
    int64_t stress_count = parse_ids(line, stress, 1024);
    if (!read_line(case_file, text, sizeof text)) return 1;
    fclose(case_file);
    if (count != stress_count || count == 0) { fprintf(stderr, "bad speech case\n"); return 1; }

    double t0 = now_ms();
    OrtBridgeSession *voice = ortb_open(argv[1], 2, error, sizeof error);
    if (!voice) { fprintf(stderr, "voice: %s\n", error); return 1; }
    double t1 = now_ms();
    float *audio = NULL;
    int64_t samples = ortb_speak(voice, tokens, stress, count, 0, 1.5f, 0.0f, 1.0f, &audio, error, sizeof error);
    double t2 = now_ms();
    if (samples <= 0) { fprintf(stderr, "speak: %s\n", error); return 1; }
    printf("voice: loaded in %.0f ms, %lld samples (%.2f s at 24 kHz) in %.0f ms\n",
           t1 - t0, (long long)samples, samples / 24000.0, t2 - t1);

    // 24 kHz to 16 kHz by linear interpolation; good enough for this check.
    int64_t resampled = samples * 2 / 3;
    float *pcm = malloc((size_t)resampled * sizeof *pcm);
    for (int64_t i = 0; i < resampled; i++) {
        double position = i * 1.5;
        int64_t k = (int64_t)position;
        double f = position - k;
        float a = audio[k], b = k + 1 < samples ? audio[k + 1] : audio[k];
        pcm[i] = (float)(a + (b - a) * f);
    }
    ortb_free(audio);

    double t3 = now_ms();
    OrtBridgeSession *recogniser = ortb_open(argv[2], 4, error, sizeof error);
    if (!recogniser) { fprintf(stderr, "recogniser: %s\n", error); return 1; }
    double t4 = now_ms();
    int64_t capacity = resampled / 320 + 16;
    int32_t *classes = malloc((size_t)capacity * sizeof *classes);
    int64_t width = 0;
    int64_t frames = ortb_recognise(recogniser, pcm, resampled, classes, capacity, &width, error, sizeof error);
    double t5 = now_ms();
    if (frames < 0) { fprintf(stderr, "recognise: %s\n", error); return 1; }
    if (width != label_count) { fprintf(stderr, "%lld classes but %d labels\n", (long long)width, label_count); return 1; }

    char heard[8192] = {0};
    size_t n = 0;
    int32_t previous = -1;
    for (int64_t t = 0; t < frames; t++) {
        int32_t c = classes[t];
        if (c != 0 && c != previous) {
            size_t len = strlen(labels[c]);
            if (n + len + 1 < sizeof heard) { memcpy(heard + n, labels[c], len); n += len; }
        }
        previous = c;
    }
    heard[n] = 0;
    printf("recogniser: loaded in %.0f ms, %lld frames in %.0f ms\n", t4 - t3, (long long)frames, t5 - t4);

    char want[8192], got[8192];
    simplify(text, want, sizeof want);
    simplify(heard, got, sizeof got);
    double cer = strlen(want) ? (double)distance(want, got) / strlen(want) : 1.0;
    printf("said:  %s\nheard: %s\ncharacter error rate %.3f\n", want, got, cer);

    ortb_close(voice);
    ortb_close(recogniser);
    free(pcm);
    free(classes);
    return cer <= 0.25 ? 0 : 1;
}
