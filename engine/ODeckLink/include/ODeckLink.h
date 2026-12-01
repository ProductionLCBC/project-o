// ODeckLink — Spec 4 §10 and §14: the C face of the DeckLink module.
//
// "Objective-C++ is confined to the DeckLink module." This header is the whole
// surface the Swift DeckLink sink and clock use: open a card by its persistent
// id, enable an output mode, schedule video and audio against the card's
// stream time, read the hardware clock and the reference status, and receive
// completion callbacks. ODeckLink.mm implements it over the Blackmagic SDK
// (vendor/DeckLinkSDK); ODeckLinkStub.c implements it when the SDK is absent
// and reports every card as unavailable, so the engine builds and runs with the
// output paused instead of failing to link.

#ifndef ODECKLINK_H
#define ODECKLINK_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Result codes. Zero is success.
typedef enum odl_status {
    ODL_OK = 0,
    ODL_ERR_UNAVAILABLE = 1,   // no SDK, no driver, or no card
    ODL_ERR_NOT_FOUND = 2,     // no card with that persistent id
    ODL_ERR_MODE = 3,          // the mode or pixel format is not supported
    ODL_ERR_STATE = 4,         // playback not started, already started, or stopped
    ODL_ERR_SCHEDULE = 5,      // the card refused the frame or samples
    ODL_ERR_INTERNAL = 6
} odl_status_t;

/// Spec 4 §10 — "10-bit YUV (v210) frames, limited range, Rec.709".
typedef enum odl_pixel_format {
    ODL_PIXEL_V210 = 0,
    ODL_PIXEL_BGRA8 = 1
} odl_pixel_format_t;

/// Spec 1 §3 — an output `format`: width, height, rate {num, den}, interlaced.
typedef struct odl_mode {
    int32_t width;
    int32_t height;
    int32_t rate_num;
    int32_t rate_den;
    bool interlaced;
} odl_mode_t;

/// Spec 4 §10 — "Embedded audio is enabled on the same output at 48 kHz,
/// 24-bit in 32-bit words".
typedef struct odl_audio_config {
    int32_t channel_count;   // 0 disables embedded audio
} odl_audio_config_t;

/// Spec 4 §10 — "the completion callback reports completed, displayedLate,
/// dropped or flushed per frame".
typedef enum odl_completion {
    ODL_COMPLETED = 0,
    ODL_DISPLAYED_LATE = 1,
    ODL_DROPPED = 2,
    ODL_FLUSHED = 3
} odl_completion_t;

typedef struct odl_device odl_device_t;

/// Called on the SDK's callback thread when a scheduled frame finishes.
typedef void (*odl_frame_completed_cb)(void *context, void *frame_context, odl_completion_t result);
/// Called when playback stops for a reason the sink did not ask for.
typedef void (*odl_playback_stopped_cb)(void *context);

/// True when the SDK was compiled in and the Desktop Video driver's framework
/// loads (/Library/Frameworks/DeckLinkAPI.framework); false for the stub and
/// on a Mac without the driver.
bool odl_sdk_available(void);

#define ODL_PORT_ID_BYTES 32
#define ODL_PORT_NAME_BYTES 128
#define ODL_PORT_MODES 64

/// Spec 10 §3, the `devices` query — "DeckLink output ports (`decklink:<id>`,
/// name, the modes it plays)": one port that can play.
typedef struct odl_port {
    char persistent_id[ODL_PORT_ID_BYTES];   // the SDK's persistent id as lowercase hex, the form outputs.json holds
    char name[ODL_PORT_NAME_BYTES];          // the port's display name, UTF-8
    int32_t mode_count;                      // how many of `modes` are filled
    odl_mode_t modes[ODL_PORT_MODES];
} odl_port_t;

/// Spec 10 §13 — "ports in the order the driver lists them": fills `ports`
/// with up to `capacity` output ports in that order and returns how many the
/// driver has in all, which may be more than `capacity`. Zero from the stub,
/// without the driver and without a card.
int32_t odl_list_output_ports(odl_port_t *ports, int32_t capacity);

/// Opens the output of the card whose persistent id is `persistent_id`
/// (Spec 1 §3: "DeckLink port persistent ID"). Returns ODL_ERR_UNAVAILABLE
/// from the stub.
odl_status_t odl_open(const char *persistent_id, odl_device_t **out_device);
void odl_close(odl_device_t *device);

odl_status_t odl_set_callbacks(odl_device_t *device, odl_frame_completed_cb on_completed,
                               odl_playback_stopped_cb on_stopped, void *context);

/// Enables the output in `mode` with `format` and optional embedded audio. A
/// card that refuses the audio keeps its video: the call succeeds and
/// odl_schedule_audio then reports ODL_ERR_STATE.
odl_status_t odl_enable_output(odl_device_t *device, odl_mode_t mode, odl_pixel_format_t format,
                               odl_audio_config_t audio);
odl_status_t odl_disable_output(odl_device_t *device);

/// Starts scheduled playback at `start_time` on the `time_scale` stream clock.
odl_status_t odl_start_playback(odl_device_t *device, int64_t start_time, int64_t time_scale);
odl_status_t odl_stop_playback(odl_device_t *device);

/// Schedules one frame whose bytes the caller keeps valid until its completion
/// callback (Spec 4 §10: "an MTLBuffer with shared storage that the card reads
/// by DMA through a custom frame buffer object").
odl_status_t odl_schedule_video(odl_device_t *device, const void *bytes, int32_t row_bytes,
                                int64_t display_time, int64_t duration, int64_t time_scale,
                                void *frame_context);

/// Schedules interleaved 32-bit integer samples (24-bit in 32) against stream time.
odl_status_t odl_schedule_audio(odl_device_t *device, const int32_t *samples, uint32_t frame_count,
                                int64_t stream_time, int64_t time_scale, uint32_t *out_written);

/// Spec 4 §2 — "The DeckLink hardware clock". `out_time` in `time_scale` units.
odl_status_t odl_hardware_time(odl_device_t *device, int64_t time_scale, int64_t *out_time,
                               int64_t *out_ticks_per_frame);

/// Spec 4 §10 — "Frames are scheduled ... on the card's stream time": where
/// playback is on that clock now, in `time_scale` units. ODL_ERR_STATE while
/// playback isn't running.
odl_status_t odl_stream_time(odl_device_t *device, int64_t time_scale, int64_t *out_time);

/// Spec 4 §10 — "Reference lock status is read from the card and reported".
odl_status_t odl_reference_locked(odl_device_t *device, bool *out_locked);

/// How many frames the card holds that are scheduled and not yet displayed.
odl_status_t odl_buffered_video_frames(odl_device_t *device, uint32_t *out_count);

// MARK: - Input capture (Spec 4 §15, the capture rig)
//
// "Three hours on the test bench with capture of both outputs": the bench's
// card has its SDI output cabled to its own input (Area 7, 2026-11-22), and
// `oengine capture` reads that input. The engine itself captures nothing in v1
// (live inputs are v1.5); this is the capture check's only way in.

typedef struct odl_input odl_input_t;

/// One frame from the input, valid only during the callback.
typedef struct odl_input_frame {
    const void *bytes;            // v210, row_bytes a row; NULL when there is no signal
    int32_t row_bytes;
    int32_t width;
    int32_t height;
    bool no_signal;               // the card reported no input source
    int64_t hardware_time_ns;     // the frame's time on the input's hardware clock
    const int32_t *audio;         // interleaved 32-bit samples, NULL when none came
    int32_t audio_frames;
    int32_t audio_channels;
} odl_input_frame_t;

/// Called on the SDK's thread for every frame the input delivers.
typedef void (*odl_input_frame_cb)(void *context, const odl_input_frame_t *frame);
/// Called when the input detects a signal in another mode than the one enabled.
typedef void (*odl_input_format_cb)(void *context, odl_mode_t detected);

/// Opens the input of the card whose persistent id is `persistent_id` (the
/// same forms odl_open takes). Returns ODL_ERR_UNAVAILABLE from the stub.
odl_status_t odl_input_open(const char *persistent_id, odl_input_t **out_input);
void odl_input_close(odl_input_t *input);

/// Enables v210 capture in `mode` with `audio_channels` of embedded audio
/// (0, 2, 8 or 16; 48 kHz, 32-bit) and starts the streams.
odl_status_t odl_input_start(odl_input_t *input, odl_mode_t mode, int32_t audio_channels,
                             odl_input_frame_cb on_frame, odl_input_format_cb on_format, void *context);
odl_status_t odl_input_stop(odl_input_t *input);

#ifdef __cplusplus
}
#endif

#endif
