#include "braw_decode.h"

#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures = 0;

#define EXPECT_TRUE(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s (line %d): %s\n", msg, __LINE__, braw_last_error()); \
        failures++; \
    } else { \
        printf("PASS: %s\n", msg); \
    } \
} while (0)

static void test_null_and_invalid_arguments(void)
{
    braw_clip *clip = NULL;
    braw_info info;
    unsigned char buf[16];

    EXPECT_TRUE(braw_open(NULL, &clip) != 0 && clip == NULL, "braw_open rejects NULL path");
    EXPECT_TRUE(strlen(braw_last_error()) > 0 && strcmp(braw_last_error(), "not implemented") != 0,
                "braw_last_error returns meaningful message on NULL path");

    EXPECT_TRUE(braw_open("/nonexistent/clip.braw", NULL) != 0, "braw_open rejects NULL out pointer");
    EXPECT_TRUE(braw_open_ex("/nonexistent/clip.braw", NULL, 3, &clip) != 0, "braw_open_ex rejects invalid scale 3");
    EXPECT_TRUE(braw_get_info(NULL, &info) != 0, "braw_get_info rejects NULL clip");
    EXPECT_TRUE(braw_read_frame(NULL, 0, buf, sizeof(buf)) != 0, "braw_read_frame rejects NULL clip");
    braw_close(NULL); /* must not crash */

    EXPECT_TRUE(braw_open("/nonexistent/path/does_not_exist_12345.braw", &clip) != 0 && clip == NULL,
                "braw_open fails cleanly on missing file");
    EXPECT_TRUE(strlen(braw_last_error()) > 0 && strcmp(braw_last_error(), "not implemented") != 0,
                "braw_last_error populated on missing file");

    braw_audio_info ainfo;
    int32_t samples_read = -1;
    EXPECT_TRUE(braw_open_fd(-1, "bad.braw", NULL, 8, &clip) != 0 && clip == NULL,
                "braw_open_fd rejects negative fd");
    EXPECT_TRUE(strcmp(braw_last_error(), "not implemented") != 0,
                "braw_open_fd sets real error message on negative fd");
    EXPECT_TRUE(braw_open_fd(0, "bad.braw", NULL, 3, &clip) != 0 && clip == NULL,
                "braw_open_fd rejects invalid scale 3");
    EXPECT_TRUE(braw_open_fd(0, "bad.braw", NULL, 8, NULL) != 0,
                "braw_open_fd rejects NULL out pointer");
    EXPECT_TRUE(braw_get_audio_info(NULL, &ainfo) != 0,
                "braw_get_audio_info rejects NULL clip");
    EXPECT_TRUE(braw_read_audio_samples(NULL, 0, 16, buf, sizeof(buf), &samples_read) != 0,
                "braw_read_audio_samples rejects NULL clip");
}

static int copy_file(const char *src_path, const char *dst_path)
{
    FILE *in = fopen(src_path, "rb");
    if (!in) return -1;
    FILE *out = fopen(dst_path, "wb");
    if (!out) {
        fclose(in);
        return -1;
    }
    unsigned char chunk[65536];
    size_t n = 0;
    while ((n = fread(chunk, 1, sizeof(chunk), in)) > 0) {
        if (fwrite(chunk, 1, n, out) != n) {
            fclose(in);
            fclose(out);
            return -1;
        }
    }
    fclose(in);
    if (fclose(out) != 0) return -1;
    return 0;
}

static void test_fd_open_and_audio(const char *clip_path)
{
    braw_clip *ref_clip = NULL;
    braw_info ref_info;
    memset(&ref_info, 0, sizeof(ref_info));
    if (braw_open_ex(clip_path, NULL, 8, &ref_clip) != 0 || ref_clip == NULL) {
        fprintf(stderr, "FAIL: reference braw_open_ex failed\n");
        failures++;
        return;
    }
    braw_get_info(ref_clip, &ref_info);
    size_t needed = (size_t)ref_info.width * (size_t)ref_info.height * 4u;
    unsigned char *ref_buf = (unsigned char *)calloc(1, needed);
    unsigned char *fd_buf = (unsigned char *)calloc(1, needed);
    if (!ref_buf || !fd_buf) {
        fprintf(stderr, "FAIL: out of memory in test_fd_open_and_audio\n");
        failures++;
        free(ref_buf);
        free(fd_buf);
        braw_close(ref_clip);
        return;
    }
    EXPECT_TRUE(braw_read_frame(ref_clip, 0, ref_buf, needed) == 0, "reference frame 0 decoded");

    /* Audio extraction checks on reference clip */
    braw_audio_info ainfo;
    memset(&ainfo, 0, sizeof(ainfo));
    int arc = braw_get_audio_info(ref_clip, &ainfo);
    EXPECT_TRUE(arc == 0, "braw_get_audio_info succeeds on real clip");
    EXPECT_TRUE(ainfo.channels == ref_info.audio_channels, "braw_audio_info channels match braw_info");
    if (arc == 0 && ainfo.channels > 0) {
        EXPECT_TRUE(ainfo.sample_rate > 0, "audio sample_rate is positive");
        EXPECT_TRUE(ainfo.bit_depth == 16 || ainfo.bit_depth == 24 || ainfo.bit_depth == 32,
                    "audio bit_depth is 16, 24, or 32");
        EXPECT_TRUE(ainfo.sample_count > 0, "audio sample_count is positive");

        size_t bytes_per_frame = (size_t)ainfo.channels * (size_t)(ainfo.bit_depth / 8);
        size_t audio_cap = 512u * bytes_per_frame;
        unsigned char *pcm = (unsigned char *)calloc(1, audio_cap);
        int32_t samples_read = -1;
        EXPECT_TRUE(braw_read_audio_samples(ref_clip, 0, 512, pcm, 1, &samples_read) != 0,
                    "braw_read_audio_samples rejects undersized buffer");
        int rrc = braw_read_audio_samples(ref_clip, 0, 512, pcm, audio_cap, &samples_read);
        EXPECT_TRUE(rrc == 0 && samples_read > 0 && samples_read <= 512,
                    "braw_read_audio_samples reads PCM sample frames");
        int eof_rc = braw_read_audio_samples(ref_clip, ainfo.sample_count, 64, pcm, audio_cap, &samples_read);
        EXPECT_TRUE(eof_rc == 0 && samples_read == 0,
                    "braw_read_audio_samples returns 0 samples at EOF");
        free(pcm);
    }
    braw_close(ref_clip);

    /* Simulate TCC-protected folder: open FD first, then chmod 0000 parent dir so path open fails */
    char tmp_template[] = "/tmp/braw_tcc_fd_test.XXXXXX";
    char *tmp_dir = mkdtemp(tmp_template);
    if (!tmp_dir) {
        fprintf(stderr, "FAIL: mkdtemp failed\n");
        failures++;
        free(ref_buf);
        free(fd_buf);
        return;
    }

    char protected_clip[512];
    snprintf(protected_clip, sizeof(protected_clip), "%s/protected.braw", tmp_dir);
    if (copy_file(clip_path, protected_clip) != 0) {
        fprintf(stderr, "FAIL: copy_file failed\n");
        failures++;
        rmdir(tmp_dir);
        free(ref_buf);
        free(fd_buf);
        return;
    }

    int probe_fd_before = open("/dev/null", O_RDONLY);
    if (probe_fd_before >= 0) close(probe_fd_before);

    int raw_fd = open(protected_clip, O_RDONLY);
    EXPECT_TRUE(raw_fd >= 0, "opened POSIX fd before restricting parent directory");

    if (raw_fd >= 0 && geteuid() != 0) {
        chmod(tmp_dir, 0000);
        braw_clip *denied = NULL;
        EXPECT_TRUE(braw_open_ex(protected_clip, NULL, 8, &denied) != 0 && denied == NULL,
                    "path-based braw_open_ex fails when parent directory denies traversal");
    }

    braw_clip *fd_clip = NULL;
    int fd_rc = braw_open_fd(raw_fd, "protected.braw", NULL, 8, &fd_clip);
    /* Close caller's fd immediately to verify braw_open_fd duplicated it */
    if (raw_fd >= 0) close(raw_fd);

    EXPECT_TRUE(fd_rc == 0 && fd_clip != NULL, "braw_open_fd succeeds from open fd even in chmod 0000 dir");
    if (fd_rc == 0 && fd_clip != NULL) {
        braw_info fd_info;
        memset(&fd_info, 0, sizeof(fd_info));
        EXPECT_TRUE(braw_get_info(fd_clip, &fd_info) == 0 &&
                    fd_info.width == ref_info.width &&
                    fd_info.height == ref_info.height &&
                    fd_info.frame_count == ref_info.frame_count,
                    "braw_open_fd metadata matches path-opened clip");
        int dec_rc = braw_read_frame(fd_clip, 0, fd_buf, needed);
        EXPECT_TRUE(dec_rc == 0 && memcmp(ref_buf, fd_buf, needed) == 0,
                    "braw_open_fd decodes frame 0 byte-identical after caller closed fd");
        braw_close(fd_clip);
    }

    int probe_fd_after = open("/dev/null", O_RDONLY);
    if (probe_fd_after >= 0) close(probe_fd_after);
    EXPECT_TRUE(probe_fd_before == probe_fd_after, "braw_open_fd + braw_close leaves zero leaked file descriptors");

    chmod(tmp_dir, 0700);
    unlink(protected_clip);
    rmdir(tmp_dir);
    free(ref_buf);
    free(fd_buf);
}

static void test_real_clip(const char *clip_path)
{
    braw_clip *clip = NULL;
    braw_info info;
    memset(&info, 0, sizeof(info));

    int rc = braw_open_ex(clip_path, NULL, 8, &clip);
    EXPECT_TRUE(rc == 0 && clip != NULL, "braw_open_ex opens real clip at scale 8");
    if (rc != 0 || clip == NULL) {
        return;
    }

    rc = braw_get_info(clip, &info);
    EXPECT_TRUE(rc == 0, "braw_get_info succeeds on real clip");
    EXPECT_TRUE(info.width > 0 && info.height > 0, "active dimensions are positive");
    EXPECT_TRUE(info.frame_count > 0, "frame_count is positive");
    EXPECT_TRUE(info.fps > 0.0, "fps is positive");
    EXPECT_TRUE(info.audio_channels >= 0, "audio_channels is non-negative");

    size_t needed = (size_t)info.width * (size_t)info.height * 4u;
    unsigned char *buf1 = (unsigned char *)calloc(1, needed);
    unsigned char *buf2 = (unsigned char *)calloc(1, needed);
    if (buf1 == NULL || buf2 == NULL) {
        fprintf(stderr, "FAIL: out of memory\n");
        failures++;
        free(buf1);
        free(buf2);
        braw_close(clip);
        return;
    }

    EXPECT_TRUE(braw_read_frame(clip, 0, buf1, needed - 1) != 0, "braw_read_frame rejects undersized capacity");
    EXPECT_TRUE(braw_read_frame(clip, -1, buf1, needed) != 0, "braw_read_frame rejects negative frame index");
    EXPECT_TRUE(braw_read_frame(clip, info.frame_count, buf1, needed) != 0, "braw_read_frame rejects out-of-range frame index");

    rc = braw_read_frame(clip, 0, buf1, needed);
    EXPECT_TRUE(rc == 0, "braw_read_frame decodes frame 0");

    /* Check alpha bytes are non-zero (actual RGBA image populated) */
    int any_nonzero = 0;
    for (size_t i = 0; i < needed; ++i) {
        if (buf1[i] != 0) {
            any_nonzero = 1;
            break;
        }
    }
    EXPECT_TRUE(any_nonzero, "decoded RGBA buffer contains non-zero pixel data");

    rc = braw_read_frame(clip, 0, buf2, needed);
    EXPECT_TRUE(rc == 0 && memcmp(buf1, buf2, needed) == 0, "repeated decode of frame 0 is byte-identical");

    free(buf1);
    free(buf2);
    braw_close(clip);
}

int main(int argc, char **argv)
{
    test_null_and_invalid_arguments();
    if (argc >= 2 && argv[1] != NULL && argv[1][0] != '\0') {
        test_real_clip(argv[1]);
        test_fd_open_and_audio(argv[1]);
    }
    if (failures > 0) {
        fprintf(stderr, "c_api_test FAILED with %d failure(s)\n", failures);
        return 1;
    }
    printf("c_api_test PASSED\n");
    return 0;
}
