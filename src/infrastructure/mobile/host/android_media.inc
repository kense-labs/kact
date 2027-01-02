
#include <android/asset_manager_jni.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaExtractor.h>
#include <time.h>

static int km_voice_on_main(void) { return gettid() == getpid(); }

static int km_pcm_format(AMediaCodec *codec, int32_t *rate, int32_t *channels) {
    AMediaFormat *fmt = AMediaCodec_getOutputFormat(codec);
    if (!fmt) return 0;
    int32_t encoding;
    int ok = AMediaFormat_getInt32(fmt, "sample-rate", rate) &&
             AMediaFormat_getInt32(fmt, "channel-count", channels) &&
             *rate >= KM_MIN_HZ && *rate <= KM_MAX_HZ && (*channels == 1 || *channels == 2) &&
             (!AMediaFormat_getInt32(fmt, "pcm-encoding", &encoding) || encoding == 2);
    AMediaFormat_delete(fmt);
    return ok;
}

static int km_decode_track(AMediaExtractor *extractor, AMediaCodec *codec, KmVoiceWave *wave) {
    int exhausted = 0, eos = 0;
    int32_t rate = 0, channels = 0;
    struct timespec start, now;
    if (clock_gettime(CLOCK_MONOTONIC, &start)) return 0;
    for (;;) {
        if (clock_gettime(CLOCK_MONOTONIC, &now) || now.tv_sec - start.tv_sec >= 30) return 0;
        if (!eos) {
            ssize_t id = AMediaCodec_dequeueInputBuffer(codec, 1000);
            if (id >= 0) {
                if (exhausted) {
                    if (AMediaCodec_queueInputBuffer(codec, id, 0, 0, 0,
                            AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != AMEDIA_OK) return 0;
                    eos = 1;
                } else {
                    size_t capacity;
                    uint8_t *data = AMediaCodec_getInputBuffer(codec, id, &capacity);
                    if (!data || !capacity) return 0;
                    ssize_t size = AMediaExtractor_readSampleData(extractor, data, capacity);
                    int64_t pts = AMediaExtractor_getSampleTime(extractor);
                    if (size <= 0 || (size_t)size > capacity ||
                        AMediaCodec_queueInputBuffer(codec, id, 0, size, pts < 0 ? 0 : pts, 0) != AMEDIA_OK) return 0;
                    exhausted = !AMediaExtractor_advance(extractor);
                }
            } else if (id != AMEDIACODEC_INFO_TRY_AGAIN_LATER) return 0;
        }
        AMediaCodecBufferInfo info = {0};
        ssize_t id = AMediaCodec_dequeueOutputBuffer(codec, &info, eos ? 5000 : 1000);
        if (id == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            if (!km_pcm_format(codec, &rate, &channels)) return 0;
        } else if (id >= 0) {
            int ok = info.size >= 0 && info.offset >= 0;
            if (ok && info.size > 0 && !(info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG)) {
                size_t capacity;
                uint8_t *data = AMediaCodec_getOutputBuffer(codec, id, &capacity);
                ok = data && (size_t)info.offset <= capacity && (size_t)info.size <= capacity - info.offset &&
                     (rate || km_pcm_format(codec, &rate, &channels)) &&
                     km_wave_feed(wave, data + info.offset, info.size, rate, channels);
            }
            if (AMediaCodec_releaseOutputBuffer(codec, id, false) != AMEDIA_OK || !ok) return 0;
            if (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) return eos && wave->frames > 0;
        } else if (id != AMEDIACODEC_INFO_TRY_AGAIN_LATER && id != AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            return 0;
        }
    }
}

static int km_voice_unpack(const char *path, int fd, int32_t bytes, KmVoiceWave *wave) {
    (void)path;
    AMediaExtractor *extractor = AMediaExtractor_new();
    if (!extractor) return 0;
    int ok = 0;
    if (AMediaExtractor_setDataSourceFd(extractor, fd, 0, bytes) == AMEDIA_OK) {
        size_t count = AMediaExtractor_getTrackCount(extractor);
        for (size_t i = 0; i < count; ++i) {
            AMediaFormat *fmt = AMediaExtractor_getTrackFormat(extractor, i);
            if (!fmt) break;
            const char *mime;
            if (!AMediaFormat_getString(fmt, "mime", &mime) || !mime || strncmp(mime, "audio/", 6)) {
                AMediaFormat_delete(fmt);
                continue;
            }
            int64_t duration;
            if ((!AMediaFormat_getInt64(fmt, "durationUs", &duration) ||
                 duration <= (int64_t)KM_VOICE_SECONDS * 1000000) &&
                AMediaExtractor_selectTrack(extractor, i) == AMEDIA_OK) {
                AMediaCodec *codec = AMediaCodec_createDecoderByType(mime);
                if (codec) {
                    if (AMediaCodec_configure(codec, fmt, NULL, NULL, 0) == AMEDIA_OK &&
                        AMediaCodec_start(codec) == AMEDIA_OK) {
                        ok = km_decode_track(extractor, codec, wave);
                        AMediaCodec_stop(codec);
                    }
                    AMediaCodec_delete(codec);
                }
            }
            AMediaFormat_delete(fmt);
            break;
        }
    }
    AMediaExtractor_delete(extractor);
    return ok;
}

KM_EXPORT int32_t kmobile_host_read_asset(const uint8_t *name, int32_t name_len, uint8_t *dst, int32_t cap) {
    char path[8 + KM_ASSET_NAME + 1] = "kmobile/";
    if (km_voice_on_main() || !dst || cap <= 0 || !km_asset_leaf(name, name_len, path + 8) ||
        !g_bridge_cls || !g_mid_assets) return 0;
    int attached;
    JNIEnv *env = km_get_env(&attached);
    if (!env) return 0;
    int32_t result = 0;
    jobject ref = (*env)->CallStaticObjectMethod(env, g_bridge_cls, g_mid_assets);
    if (!km_jni_clear_exc(env) && ref) {
        AAssetManager *assets = AAssetManager_fromJava(env, ref);
        AAsset *asset = !km_jni_clear_exc(env) && assets ?
            AAssetManager_open(assets, path, AASSET_MODE_STREAMING) : NULL;
        if (asset) {
            off_t size = AAsset_getLength(asset);
            if (size > 0 && size <= cap && size <= KM_ASSET_BYTES) {
                int32_t pos = 0;
                while (pos < size) {
                    int n = AAsset_read(asset, dst + pos, size - pos);
                    if (n <= 0) break;
                    pos += n;
                }
                if (pos == size) result = pos;
            }
            AAsset_close(asset);
        }
    }
    if (ref) (*env)->DeleteLocalRef(env, ref);
    km_rel_env(attached);
    return result;
}

