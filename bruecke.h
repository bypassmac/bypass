// Gemeinsamer Brücken-Kopf für swiftc (nur einer erlaubt): PlayStation Remote Play (+ Mikrofon, Xbox-Ton)
#include "fernspiel/pr_shim.h"
#include "mikro_bruecke.h"
// Xbox Remote Play: eigenes Tongerät für WebRTC (M158). Das Framework exportiert RTCAudioDevice.h nicht – die Erklärungen
// hier entsprechen sdk/objc/components/audio/RTCAudioDevice.h (Namen + Typ-Kodierungen im Binärteil geprüft:
// RTCAudioDeviceDelegate-Protokoll in __objc_protolist, Selektoren initializeWithDelegate:, getPlayoutData, deliverRecordedData …).
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <WebRTC/RTCMacros.h>
NS_ASSUME_NONNULL_BEGIN
typedef OSStatus (^RTC_OBJC_TYPE(RTCAudioDeviceGetPlayoutDataBlock))(AudioUnitRenderActionFlags *_Nonnull actionFlags,
    const AudioTimeStamp *_Nonnull timestamp, NSInteger inputBusNumber, UInt32 frameCount, AudioBufferList *_Nonnull outputData);
typedef OSStatus (^RTC_OBJC_TYPE(RTCAudioDeviceRenderRecordedDataBlock))(AudioUnitRenderActionFlags *_Nonnull actionFlags,
    const AudioTimeStamp *_Nonnull timestamp, NSInteger inputBusNumber, UInt32 frameCount, AudioBufferList *_Nonnull inputData,
    void *_Nullable renderContext);
typedef OSStatus (^RTC_OBJC_TYPE(RTCAudioDeviceDeliverRecordedDataBlock))(AudioUnitRenderActionFlags *_Nonnull actionFlags,
    const AudioTimeStamp *_Nonnull timestamp, NSInteger inputBusNumber, UInt32 frameCount, const AudioBufferList *_Nullable inputData,
    void *_Nullable renderContext, NS_NOESCAPE RTC_OBJC_TYPE(RTCAudioDeviceRenderRecordedDataBlock) _Nullable renderBlock);

@protocol RTC_OBJC_TYPE(RTCAudioDeviceDelegate) <NSObject>
@property(readonly, nonnull) RTC_OBJC_TYPE(RTCAudioDeviceDeliverRecordedDataBlock) deliverRecordedData;
@property(readonly) double preferredInputSampleRate;
@property(readonly) NSTimeInterval preferredInputIOBufferDuration;
@property(readonly) double preferredOutputSampleRate;
@property(readonly) NSTimeInterval preferredOutputIOBufferDuration;
@property(readonly, nonnull) RTC_OBJC_TYPE(RTCAudioDeviceGetPlayoutDataBlock) getPlayoutData;
- (void)notifyAudioInputParametersChange;
- (void)notifyAudioOutputParametersChange;
- (void)notifyAudioInputInterrupted;
- (void)notifyAudioOutputInterrupted;
- (void)dispatchAsync:(dispatch_block_t)block;
- (void)dispatchSync:(dispatch_block_t)block;
@end

@protocol RTC_OBJC_TYPE(RTCAudioDevice) <NSObject>
@property(readonly) double deviceInputSampleRate;
@property(readonly) NSTimeInterval inputIOBufferDuration;
@property(readonly) NSInteger inputNumberOfChannels;
@property(readonly) NSTimeInterval inputLatency;
@property(readonly) double deviceOutputSampleRate;
@property(readonly) NSTimeInterval outputIOBufferDuration;
@property(readonly) NSInteger outputNumberOfChannels;
@property(readonly) NSTimeInterval outputLatency;
@property(readonly) BOOL isInitialized;
- (BOOL)initializeWithDelegate:(id<RTC_OBJC_TYPE(RTCAudioDeviceDelegate)>)delegate;
- (BOOL)terminateDevice;
@property(readonly) BOOL isPlayoutInitialized;
- (BOOL)initializePlayout;
@property(readonly) BOOL isPlaying;
- (BOOL)startPlayout;
- (BOOL)stopPlayout;
@property(readonly) BOOL isRecordingInitialized;
- (BOOL)initializeRecording;
@property(readonly) BOOL isRecording;
- (BOOL)startRecording;
- (BOOL)stopRecording;
@end
NS_ASSUME_NONNULL_END
// Bildbrücke an Bypass Studio (Mach-Ports, IOSurface, Ton-Ring)
#include "bildbruecke.h"
