
// Shared native host boundary. Only called from a worker, never takes the
// K frame/audio locks or changes recording, playback or the audio session.
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static int km_asset_leaf(const uint8_t *name, int32_t n, char *out) {
    if (!name || n < 1 || n > KM_ASSET_NAME) return 0;
    for (int i = 0; i < n; ++i) {
        uint8_t c = name[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || (i && (c == '-' || c == '.' || c == '_')))) return 0;
    }
    memcpy(out, name, n);
    out[n] = 0;
    return 1;
}

static int km_voice_path(const uint8_t *p, int32_t n, char *out) {
    if (!p || n < 1 || n > 512 || memchr(p, 0, n)) return 0;
    memcpy(out, p, n);
    out[n] = 0;
    return 1;
}

static int km_open_regular(const char *path, int32_t limit, int32_t *bytes) {
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > limit) {
        close(fd);
        return -1;
    }
    *bytes = (int32_t)st.st_size;
    return fd;
}

typedef struct {
    int32_t rate, channels, frames, samples, weight;
    int64_t sum;
    uint8_t bytes[KM_WAVE_BYTES];
} KmVoiceWave;

static void km_wave_le16(uint8_t *p, uint16_t value) {
    p[0] = (uint8_t)value;
    p[1] = (uint8_t)(value >> 8);
}

static void km_wave_le32(uint8_t *p, uint32_t value) {
    km_wave_le16(p, value);
    km_wave_le16(p + 2, value >> 16);
}

static int km_wave_sample(KmVoiceWave *w) {
    if (!w->weight || w->samples >= (KM_WAVE_BYTES - 44) / 2) return 0;
    km_wave_le16(w->bytes + 44 + 2 * w->samples++, (uint16_t)(w->sum / w->weight));
    w->weight = 0;
    w->sum = 0;
    return 1;
}

// Integrate interleaved PCM16 over exact rational output sample intervals.
// Retain partial intervals across arbitrary decoder buffer boundaries.
static int km_wave_feed(KmVoiceWave *w, const uint8_t *pcm, size_t bytes, int rate, int channels) {
    if (!pcm || rate < KM_MIN_HZ || rate > KM_MAX_HZ || (channels != 1 && channels != 2) ||
        bytes % (2 * channels) || (w->frames && (rate != w->rate || channels != w->channels))) return 0;
    size_t frames = bytes / (2 * channels);
    if (frames > (size_t)(KM_VOICE_SECONDS * rate - w->frames)) return 0;
    w->frames += (int32_t)frames;
    w->rate = rate;
    w->channels = channels;
    for (size_t i = 0; i < frames; ++i, pcm += 2 * channels) {
        int32_t value = (int16_t)(pcm[0] | (pcm[1] << 8));
        if (channels == 2) value = (value + (int16_t)(pcm[2] | (pcm[3] << 8))) / 2;
        for (int left = KM_VOICE_HZ; left > 0;) {
            int take = rate - w->weight;
            if (take > left) take = left;
            left -= take;
            w->sum += (int64_t)value * take;
            w->weight += take;
            if (w->weight == rate && !km_wave_sample(w)) return 0;
        }
    }
    return 1;
}

// No file until decode and duration validation have succeeded. Never truncate
// a caller-owned file, including an existing destination alias of the input.
static int km_wave_save(KmVoiceWave *w, const char *path) {
    if (!w->frames || (w->weight && !km_wave_sample(w))) return 0;
    uint32_t payload = 2 * w->samples;
    uint8_t *p = w->bytes;
    memcpy(p, "RIFF", 4);
    km_wave_le32(p + 4, 36 + payload);
    memcpy(p + 8, "WAVEfmt ", 8);
    km_wave_le32(p + 16, 16);
    km_wave_le16(p + 20, 1);
    km_wave_le16(p + 22, 1);
    km_wave_le32(p + 24, KM_VOICE_HZ);
    km_wave_le32(p + 28, 2 * KM_VOICE_HZ);
    km_wave_le16(p + 32, 2);
    km_wave_le16(p + 34, 16);
    memcpy(p + 36, "data", 4);
    km_wave_le32(p + 40, payload);

    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return 0;
    struct stat created, current;
    int identified = !fstat(fd, &created);
    size_t at = 0;
    while (at < payload + 44) {
        ssize_t n = write(fd, p + at, payload + 44 - at);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        at += (size_t)n;
    }
    if (!close(fd) && at == payload + 44) return 1;
    if (identified && !lstat(path, &current) &&
        created.st_dev == current.st_dev && created.st_ino == current.st_ino) unlink(path);
    return 0;
}

static int km_voice_on_main(void);
static int km_voice_unpack(const char *path, int fd, int32_t bytes, KmVoiceWave *wave);

KM_EXPORT int32_t kmobile_host_audio_decode_wav(const uint8_t *src, int32_t src_len,
                                              const uint8_t *dst, int32_t dst_len) {
    char input[513], output[513];
    int32_t bytes;
    struct stat st;
    if (km_voice_on_main() || !km_voice_path(src, src_len, input) || !km_voice_path(dst, dst_len, output) ||
        !lstat(output, &st) || errno != ENOENT) return 0;
    int fd = km_open_regular(input, KM_INPUT_BYTES, &bytes);
    if (fd < 0) return 0;
    KmVoiceWave *wave = (KmVoiceWave *)calloc(1, sizeof(KmVoiceWave));
    int ok = wave && km_voice_unpack(input, fd, bytes, wave);
    close(fd);
    if (ok) ok = km_wave_save(wave, output);
    free(wave);
    return ok;
}

