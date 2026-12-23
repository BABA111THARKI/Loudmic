#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

static float gainValue = 3.0f;
static __thread BOOL inWrappedCallback = NO;

static void loadPrefs(void) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/com.babatharki.loudmic.plist"];
    NSNumber *g = prefs[@"gain"];
    if (g) gainValue = [g floatValue];
    if (gainValue < 1.0f) gainValue = 1.0f;
    if (gainValue > 10.0f) gainValue = 10.0f;
}

static void prefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    loadPrefs();
}

static void amplify(AudioBufferList *ioData, BOOL isFloat) {
    if (!ioData || gainValue <= 1.0f) return;
    for (UInt32 b = 0; b < ioData->mNumberBuffers; b++) {
        AudioBuffer *buf = &ioData->mBuffers[b];
        if (!buf->mData) continue;
        if (isFloat) {
            float *s = (float *)buf->mData;
            UInt32 n = buf->mDataByteSize / sizeof(float);
            for (UInt32 i = 0; i < n; i++) {
                float v = s[i] * gainValue;
                s[i] = v > 1.0f ? 1.0f : (v < -1.0f ? -1.0f : v);
            }
        } else {
            int16_t *s = (int16_t *)buf->mData;
            UInt32 n = buf->mDataByteSize / sizeof(int16_t);
            for (UInt32 i = 0; i < n; i++) {
                int32_t v = (int32_t)(s[i] * gainValue);
                s[i] = v > 32767 ? 32767 : (v < -32768 ? -32768 : (int16_t)v);
            }
        }
    }
}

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

%hook AVAudioNode
- (void)installTapOnBus:(AVAudioNodeBus)bus bufferSize:(AVAudioFrameCount)bufferSize
                 format:(AVAudioFormat *)format
                  block:(void (^)(AVAudioPCMBuffer *buffer, AVAudioTime *when))tapBlock {
    void (^wrapped)(AVAudioPCMBuffer *, AVAudioTime *) = ^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
        if (gainValue > 1.0f) {
            if (buffer.floatChannelData) {
                for (AVAudioChannelCount ch = 0; ch < buffer.format.channelCount; ch++) {
                    float *s = buffer.floatChannelData[ch];
                    for (AVAudioFrameCount i = 0; i < buffer.frameLength; i++) {
                        float v = s[i] * gainValue;
                        s[i] = v > 1.0f ? 1.0f : (v < -1.0f ? -1.0f : v);
                    }
                }
            } else if (buffer.int16ChannelData) {
                for (AVAudioChannelCount ch = 0; ch < buffer.format.channelCount; ch++) {
                    int16_t *s = buffer.int16ChannelData[ch];
                    for (AVAudioFrameCount i = 0; i < buffer.frameLength; i++) {
                        int32_t v = (int32_t)(s[i] * gainValue);
                        s[i] = v > 32767 ? 32767 : (v < -32768 ? -32768 : (int16_t)v);
                    }
                }
            }
        }
        tapBlock(buffer, when);
    };
    %orig(bus, bufferSize, format, wrapped);
}
%end

%hook AVAudioSession
- (BOOL)setMode:(AVAudioSessionMode)mode error:(NSError **)error {
    return %orig(AVAudioSessionModeMeasurement, error);
}
%end

%ctor {
    loadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, prefsChanged,
        CFSTR("com.babatharki.loudmic/changed"), NULL, CFNotificationSuspensionBehaviorCoalesce);
    %init;
}
