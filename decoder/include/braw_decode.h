#ifndef BRAW_DECODE_H
#define BRAW_DECODE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct braw_clip braw_clip;

typedef struct {
    int64_t frame_count;
    int64_t width;          /* active decoded width from SDK */
    int64_t height;         /* active decoded height from SDK */
    double  fps;
    int32_t audio_channels;
} braw_info;

typedef struct {
    int32_t channels;
    int32_t sample_rate;
    int32_t bit_depth;
    int64_t sample_count;
} braw_audio_info;

/* Opens a BRAW clip at full scale (scale=1) using auto-discovered SDK runtime.
 * Returns 0 on success, non-zero error code on failure (see braw_last_error()).
 */
int braw_open(const char *path, braw_clip **out);

/* Opens a BRAW clip with explicit optional api_dir (NULL for auto-discovery)
 * and power-of-2 resolution scale divisor (1, 2, 4, or 8).
 */
int braw_open_ex(const char *path, const char *api_dir, int scale, braw_clip **out);

/* Opens a BRAW clip from an already-open read-only POSIX file descriptor
 * using IBlackmagicRaw::OpenClipFromFile (no filesystem path open in SDK).
 * Duplicates `fd` internally so caller retains ownership of `fd` and may
 * close it immediately after braw_open_fd returns.
 */
int braw_open_fd(int fd, const char *display_name, const char *api_dir, int scale, braw_clip **out);

/* Reads active clip metadata into *out. Returns 0 on success. */
int braw_get_info(braw_clip *clip, braw_info *out);

/* Reads clip audio stream parameters into *out. If the clip has no audio track,
 * returns 0 with channels = 0 and sample_count = 0.
 */
int braw_get_audio_info(braw_clip *clip, braw_audio_info *out);

/* Reads up to `max_sample_frames` interleaved little-endian PCM sample frames
 * starting at `sample_frame_index` into `pcm_le_out` (`capacity` bytes).
 * Sets `*out_samples_read` to the number of sample frames read (0 at EOF).
 */
int braw_read_audio_samples(
    braw_clip *clip,
    int64_t sample_frame_index,
    int32_t max_sample_frames,
    void *pcm_le_out,
    size_t capacity,
    int32_t *out_samples_read
);

/* Decodes frame `index` (0 <= index < frame_count) into caller-owned `rgba`
 * buffer with tightly packed RGBA8 pixels (stride = width * 4).
 * `capacity` must be at least width * height * 4 bytes.
 */
int braw_read_frame(braw_clip *clip, int64_t index, void *rgba, size_t capacity);

/* Closes clip and releases all SDK resources. Safe to call with NULL. */
void braw_close(braw_clip *clip);

/* Returns thread-local human-readable error message for the last failure,
 * or empty string "" if none. Never returns NULL.
 */
const char *braw_last_error(void);

#ifdef __cplusplus
}
#endif

#endif /* BRAW_DECODE_H */
