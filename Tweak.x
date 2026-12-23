#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

static float gainValue = 200.0f;
static __thread BOOL inWrappedCallback = NO;

static void amplifyRaw(void *data, UInt32 size, BOOL isFloat) {
    if (!data) return;
    if (isFloat) {
        float *s = (float *)data;
        UInt32 n = size / sizeof(float);
        for (UInt32 i = 0; i < n; i++) {
            float v = s[i] * gainValue;
            s[i] = v > 1.0f ? 1.0f : (v < -1.0f ? -1.0f : v);
        }
    } else {
        int16_t *s = (int16_t *)data;
        UInt32 n = size / sizeof(int16_t);
        for (UInt32 i = 0; i < n; i++) {
            int32_t v = (int32_t)(s[i] * gainValue);
            s[i] = v > 32767 ? 32767 : (v < -32768 ? -32768 : (int16_t)v);
        }
    }
}

static void amplify(AudioBufferList *ioData, BOOL isFloat) {
    if (!ioData) return;
    for (UInt32 b = 0; b < ioData->mNumberBuffers; b++)
        amplifyRaw(ioData->mBuffers[b].mData, ioData->mBuffers[b].mDataByteSize, isFloat);
}

static BOOL pcmFormat(AudioStreamBasicDescription *fmt, BOOL *isFloat) {
    if (fmt->mFormatID != kAudioFormatLinearPCM) return NO;
    *isFloat = (fmt->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    return YES;
}

/* راستہ 1: آواز بند (AAC) ہونے سے پہلے */
typedef struct {
    AudioConverterRef conv;
    AudioConverterComplexInputDataProc proc;
    void *ref;
    BOOL isFloat;
    BOOL ok;
} ConvEntry;

static ConvEntry convEntries[16];
static int convCount = 0;

static ConvEntry *convFor(AudioConverterRef c) {
    for (int i = 0; i < convCount; i++)
        if (convEntries[i].conv == c) return &convEntries[i];
    return NULL;
}

static OSStatus myConvInput(AudioConverterRef inAudioConverter, UInt32 *ioNumberDataPackets,
                            AudioBufferList *ioData,
                            AudioStreamPacketDescription **outDataPacketDescription,
                            void *inUserData) {
    ConvEntry *e = (ConvEntry *)inUserData;
    OSStatus r = e->proc(inAudioConverter, ioNumberDataPackets, ioData, outDataPacketDescription, e->ref);
    if (r == noErr && e->ok && *ioNumberDataPackets > 0) amplify(ioData, e->isFloat);
    return r;
}

%hookf(OSStatus, AudioConverterFillComplexBuffer, AudioConverterRef inAudioConverter,
       AudioConverterComplexInputDataProc inInputDataProc, void *inInputDataProcUserData,
       UInt32 *ioOutputDataPacketSize, AudioBufferList *outOutputData,
       AudioStreamPacketDescription *outPacketDescription) {
    if (inInputDataProc && inInputDataProc != myConvInput) {
        ConvEntry *e = convFor(inAudioConverter);
        if (!e && convCount < 16) { e = &convEntries[convCount++]; e->conv = inAudioConverter; }
        if (e) {
            AudioStreamBasicDescription fmt;
            UInt32 size = sizeof(fmt);
            e->ok = NO;
            if (AudioConverterGetProperty(inAudioConverter, kAudioConverterCurrentInputStreamDescription, &size, &fmt) == noErr)
                e->ok = pcmFormat(&fmt, &e->isFloat);
            e->proc = inInputDataProc;
            e->ref = inInputDataProcUserData;
            return %orig(inAudioConverter, myConvInput, e, ioOutputDataPacketSize, outOutputData, outPacketDescription);
        }
    }
    return %orig;
}

%hookf(OSStatus, AudioConverterConvertComplexBuffer, AudioConverterRef inAudioConverter,
       UInt32 inNumberPCMFrames, const AudioBufferList *inputData,
       AudioBufferList *outputData, AudioStreamPacketDescription *outPacketDescription) {
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    BOOL isFloat = YES;
    if (AudioConverterGetProperty(inAudioConverter, kAudioConverterCurrentInputStreamDescription, &size, &fmt) == noErr &&
        pcmFormat(&fmt, &isFloat))
        amplify((AudioBufferList *)inputData, isFloat);
    return %orig;
}

%hookf(OSStatus, AudioConverterConvertBuffer, AudioConverterRef inAudioConverter,
       UInt32 inInputDataSize, const void *inInputData,
       UInt32 *ioOutputDataSize, void *outOutputData) {
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    BOOL isFloat = YES;
    if (AudioConverterGetProperty(inAudioConverter, kAudioConverterCurrentInputStreamDescription, &size, &fmt) == noErr &&
        pcmFormat(&fmt, &isFloat))
        amplifyRaw((void *)inInputData, inInputDataSize, isFloat);
    return %orig;
}

/* راستہ 2: mic سے سیدھی آنے والی آواز */
typedef struct {
    AudioUnit unit;
    AURenderCallback cb;
    void *ref;
    BOOL isFloat;
    BOOL fmtKnown;
} Entry;

static Entry entries[16];
static int entryCount = 0;

static Entry *entryFor(AudioUnit unit) {
    for (int i = 0; i < entryCount; i++)
        if (entries[i].unit == unit) return &entries[i];
    return NULL;
}

static OSStatus myInputCallback(void *inRefCon, AudioUnitRenderActionFlags *ioActionFlags,
                                const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber,
                                UInt32 inNumberFrames, AudioBufferList *ioData) {
    AudioUnit unit = (AudioUnit)inRefCon;
    Entry *e = entryFor(unit);
    if (!e || !e->cb) return noErr;
    inWrappedCallback = YES;
    OSStatus r = e->cb(e->ref, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, ioData);
    inWrappedCallback = NO;
    if (r == noErr && inBusNumber == 1) {
        if (!e->fmtKnown) {
            AudioStreamBasicDescription fmt;
            UInt32 size = sizeof(fmt);
            e->isFloat = YES;
            if (AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt, &size) == noErr)
                e->isFloat = (fmt.mFormatFlags & kAudioFormatFlagIsFloat) != 0;
            e->fmtKnown = YES;
        }
        amplify(ioData, e->isFloat);
    }
    return r;
}

%hookf(OSStatus, AudioUnitSetProperty, AudioUnit inUnit, AudioUnitPropertyID inID,
       AudioUnitScope inScope, AudioUnitElement inElement, const void *inData, UInt32 inDataSize) {
    if (inID == kAudioOutputUnitProperty_SetInputCallback && inData &&
        inDataSize >= sizeof(AURenderCallbackStruct)) {
        AURenderCallbackStruct *s = (AURenderCallbackStruct *)inData;
        if (s->inputProc && s->inputProc != myInputCallback) {
            Entry *e = entryFor(inUnit);
            if (!e && entryCount < 16) e = &entries[entryCount++];
            if (e) {
                e->unit = inUnit;
                e->cb = s->inputProc;
                e->ref = s->inputProcRefCon;
                e->fmtKnown = NO;
                AURenderCallbackStruct mine;
                mine.inputProc = myInputCallback;
                mine.inputProcRefCon = inUnit;
                return %orig(inUnit, inID, inScope, inElement, &mine, sizeof(mine));
            }
        }
    }
    return %orig;
}

%hookf(OSStatus, AudioUnitRender, AudioUnit inUnit, AudioUnitRenderActionFlags *ioActionFlags,
       const AudioTimeStamp *inTimeStamp, UInt32 inOutputBusNumber,
       UInt32 inNumberFrames, AudioBufferList *ioData) {
    OSStatus r = %orig;
    if (r != noErr || inOutputBusNumber != 1 || inWrappedCallback) return r;
    AudioStreamBasicDescription fmt;
    UInt32 size = sizeof(fmt);
    BOOL isFloat = YES;
    if (AudioUnitGetProperty(inUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt, &size) == noErr)
        isFloat = (fmt.mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    amplify(ioData, isFloat);
    return r;
}

/* راستہ 3: AudioQueue والی recording */
typedef struct {
    AudioQueueInputCallback cb;
    void *data;
    BOOL isFloat;
    BOOL ok;
} AQEntry;

static AQEntry aqEntries[16];
static int aqCount = 0;

static void myAQCallback(void *inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer,
                         const AudioTimeStamp *inStartTime, UInt32 inNumPackets,
                         const AudioStreamPacketDescription *inPacketDescs) {
    AQEntry *e = (AQEntry *)inUserData;
    if (e->ok && inBuffer && inBuffer->mAudioData)
        amplifyRaw(inBuffer->mAudioData, inBuffer->mAudioDataByteSize, e->isFloat);
    if (e->cb) e->cb(e->data, inAQ, inBuffer, inStartTime, inNumPackets, inPacketDescs);
}

%hookf(OSStatus, AudioQueueNewInput, const AudioStreamBasicDescription *inFormat,
       AudioQueueInputCallback inCallbackProc, void *inUserData,
       CFRunLoopRef inCallbackRunLoop, CFStringRef inCallbackRunLoopMode,
       UInt32 inFlags, AudioQueueRef *outAQ) {
    if (inCallbackProc && aqCount < 16) {
        AQEntry *e = &aqEntries[aqCount++];
        e->cb = inCallbackProc;
        e->data = inUserData;
        e->ok = inFormat && pcmFormat((AudioStreamBasicDescription *)inFormat, &e->isFloat);
        return %orig(inFormat, myAQCallback, e, inCallbackRunLoop, inCallbackRunLoopMode, inFlags, outAQ);
    }
    return %orig;
}

/* راستہ 4: AVAudioEngine والی apps */
%hook AVAudioNode
- (void)installTapOnBus:(AVAudioNodeBus)bus bufferSize:(AVAudioFrameCount)bufferSize
                 format:(AVAudioFormat *)format
                  block:(void (^)(AVAudioPCMBuffer *buffer, AVAudioTime *when))tapBlock {
    void (^wrapped)(AVAudioPCMBuffer *, AVAudioTime *) = ^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        if (buffer.floatChannelData) {
            for (AVAudioChannelCount ch = 0; ch < buffer.format.channelCount; ch++)
                amplifyRaw(buffer.floatChannelData[ch], buffer.frameLength * sizeof(float), YES);
        } else if (buffer.int16ChannelData) {
            for (AVAudioChannelCount ch = 0; ch < buffer.format.channelCount; ch++)
                amplifyRaw(buffer.int16ChannelData[ch], buffer.frameLength * sizeof(int16_t), NO);
        }
        tapBlock(buffer, when);
    };
    %orig(bus, bufferSize, format, wrapped);
}
%end

%ctor {
    %init;
}
