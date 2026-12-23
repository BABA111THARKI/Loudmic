#import <AudioToolbox/AudioToolbox.h>
#import <substrate.h>

static OSStatus (*orig_AudioUnitRender)(AudioUnit, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32, AudioBufferList *);

static OSStatus hook_AudioUnitRender(AudioUnit unit, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus, UInt32 frames, AudioBufferList *ioData) {
    OSStatus status = orig_AudioUnitRender(unit, flags, ts, bus, frames, ioData);

    // Sirf mic wala hissa (bus 1), speaker (bus 0) ko chor do
    if (status != noErr || bus != 1 || !ioData) return status;

    for (UInt32 i = 0; i < ioData->mNumberBuffers; i++) {
        AudioBuffer *buf = &ioData->mBuffers[i];
        if (!buf->mData || frames == 0) continue;

        UInt32 bytesPerSample = buf->mDataByteSize / (frames * buf->mNumberChannels);

        if (bytesPerSample == 4) { // float awaz
            float *samples = (float *)buf->mData;
            UInt32 count = buf->mDataByteSize / 4;
            for (UInt32 j = 0; j < count; j++) {
                float v = samples[j] * 200.0f;
                if (v > 1.0f) v = 1.0f;
                if (v < -1.0f) v = -1.0f;
                samples[j] = v;
            }
        } else if (bytesPerSample == 2) { // int16 awaz
            int16_t *samples = (int16_t *)buf->mData;
            UInt32 count = buf->mDataByteSize / 2;
            for (UInt32 j = 0; j < count; j++) {
                int32_t v = samples[j] * 200;
                if (v > 32767) v = 32767;
                if (v < -32768) v = -32768;
                samples[j] = (int16_t)v;
            }
        }
    }
    return status;
}

%ctor {
    MSHookFunction((void *)AudioUnitRender, (void *)hook_AudioUnitRender, (void **)&orig_AudioUnitRender);
}
