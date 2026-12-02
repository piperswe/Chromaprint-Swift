#pragma once
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <errno.h>
#include <stdio.h>
// Swift cannot import these function-like error macros.
static const int cp_av_eof = AVERROR_EOF;
static const int cp_av_again = AVERROR(EAGAIN);

// FFmpeg 5.1 introduced AVChannelLayout. Expose the small layout operations
// needed by the Swift decoder on both sides of that API transition.
#if LIBAVUTIL_VERSION_INT >= AV_VERSION_INT(57, 24, 100)
typedef AVChannelLayout CPLayout;
static inline void cp_layout_free(CPLayout *layout) { av_channel_layout_uninit(layout); }
static inline int cp_layout_copy(CPLayout *layout, const AVFrame *frame) {
    av_channel_layout_uninit(layout);
    return av_channel_layout_copy(layout, &frame->ch_layout);
}
static inline int cp_layout_matches(const CPLayout *layout, const AVFrame *frame) {
    return av_channel_layout_compare(layout, &frame->ch_layout) == 0;
}
static inline int cp_channels(const AVFrame *frame) { return frame->ch_layout.nb_channels; }
static inline int cp_layout_options(SwrContext *swr, CPLayout *input) {
    AVChannelLayout mono = AV_CHANNEL_LAYOUT_MONO;
    int result = av_opt_set_chlayout(swr, "in_chlayout", input, 0);
    return result < 0 ? result : av_opt_set_chlayout(swr, "out_chlayout", &mono, 0);
}
static inline int cp_input_channels(AVDictionary **options, int count) {
    char value[48];
    snprintf(value, sizeof(value), "%d channels", count);
    return av_dict_set(options, "ch_layout", count == 1 ? "mono" : count == 2 ? "stereo" : value, 0);
}
#else
typedef uint64_t CPLayout;
static inline void cp_layout_free(CPLayout *layout) { *layout = 0; }
static inline uint64_t cp_frame_layout(const AVFrame *frame) {
    return frame->channel_layout ? frame->channel_layout : av_get_default_channel_layout(frame->channels);
}
static inline int cp_layout_copy(CPLayout *layout, const AVFrame *frame) { *layout = cp_frame_layout(frame); return 0; }
static inline int cp_layout_matches(const CPLayout *layout, const AVFrame *frame) { return *layout == cp_frame_layout(frame); }
static inline int cp_channels(const AVFrame *frame) { return frame->channels; }
static inline int cp_layout_options(SwrContext *swr, CPLayout *input) {
    int result = av_opt_set_int(swr, "in_channel_layout", *input, 0);
    return result < 0 ? result : av_opt_set_int(swr, "out_channel_layout", AV_CH_LAYOUT_MONO, 0);
}
static inline int cp_input_channels(AVDictionary **options, int count) {
    return av_dict_set_int(options, "channels", count, 0);
}
#endif
// C's const-qualified pointer-to-pointer types vary across FFmpeg releases.
static inline int cp_audio_stream(AVFormatContext *format, const AVCodec **decoder) {
#if LIBAVFORMAT_VERSION_MAJOR < 59
    return av_find_best_stream(format, AVMEDIA_TYPE_AUDIO, -1, -1, (AVCodec **)decoder, 0);
#else
    return av_find_best_stream(format, AVMEDIA_TYPE_AUDIO, -1, -1, decoder, 0);
#endif
}
static inline int cp_convert(SwrContext *swr, int16_t *out, int capacity, AVFrame *frame) {
    uint8_t *dst = (uint8_t *)out;
    return swr_convert(swr, &dst, capacity, frame ? (const uint8_t **)frame->extended_data : NULL,
                       frame ? frame->nb_samples : 0);
}
