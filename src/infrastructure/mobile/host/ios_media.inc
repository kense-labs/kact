
static int km_voice_on_main(void) { return pthread_main_np() != 0; }

static int km_voice_unpack(const char *path, int fd, int32_t bytes, KmVoiceWave *wave) {
    (void)fd;
    (void)bytes;
    @autoreleasepool {
        @try {
            NSString *input = [NSString stringWithUTF8String:path];
            if (!input) return 0;
            NSError *error = nil;
            AVAudioFile *file = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:input]
                commonFormat:AVAudioPCMFormatInt16 interleaved:YES error:&error];
            if (!file || error) return 0;
            AVAudioFormat *format = file.processingFormat;
            double hz = format.sampleRate;
            int channels = (int)format.channelCount;
            if (!(hz >= KM_MIN_HZ && hz <= KM_MAX_HZ) || hz != (int)hz ||
                (channels != 1 && channels != 2) || format.commonFormat != AVAudioPCMFormatInt16 ||
                !format.isInterleaved || file.length > (int)hz * KM_VOICE_SECONDS) return 0;
            AVAudioPCMBuffer *chunk = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:4096];
            if (!chunk) return 0;
            for (;;) {
                chunk.frameLength = 0;
                BOOL readOK = [file readIntoBuffer:chunk error:&error];
                // AVAudioFile can signal a normal end of stream as eofErr
                // (-39) instead of a successful zero-length read.
                if (!chunk.frameLength) {
                    BOOL eof = [error.domain isEqualToString:NSOSStatusErrorDomain] && error.code == -39;
                    return wave->frames > 0 && ((readOK && !error) || eof);
                }
                if (!readOK || error) return 0;
                if (!chunk.int16ChannelData || !km_wave_feed(wave, (const uint8_t *)chunk.int16ChannelData[0],
                        chunk.frameLength * 2 * channels, (int)hz, channels)) return 0;
            }
        } @catch (NSException *exception) {
            return 0;
        }
    }
}

KM_EXPORT int32_t kmobile_host_read_asset(const uint8_t *name, int32_t name_len, uint8_t *dst, int32_t cap) {
    char leaf[KM_ASSET_NAME + 1];
    if (km_voice_on_main() || !dst || cap <= 0 || !km_asset_leaf(name, name_len, leaf)) return 0;
    @autoreleasepool {
        NSString *folder = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"kmobile"];
        NSString *path = [folder stringByAppendingPathComponent:[NSString stringWithUTF8String:leaf]];
        if (!path) return 0;
        int32_t size;
        int fd = km_open_regular(path.fileSystemRepresentation, cap < KM_ASSET_BYTES ? cap : KM_ASSET_BYTES, &size);
        if (fd < 0) return 0;
        int32_t pos = 0;
        while (pos < size) {
            ssize_t n = read(fd, dst + pos, size - pos);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            pos += (int32_t)n;
        }
        close(fd);
        return pos == size ? size : 0;
    }
}

