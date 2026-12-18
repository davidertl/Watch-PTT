// Non-variadic wrappers around opus_encoder_ctl / opus_decoder_ctl.
//
// The libopus *_ctl functions are variadic C functions which cannot be called
// from Swift. Each wrapper performs exactly one request and returns the libopus
// error code (OPUS_OK == 0 on success, a negative OPUS_* error otherwise).
#ifndef COPUS_SHIM_H
#define COPUS_SHIM_H

#include "../upstream/include/opus.h"

#ifdef __cplusplus
extern "C" {
#endif

/// OPUS_SET_BITRATE (bits per second, or OPUS_AUTO / OPUS_BITRATE_MAX).
int copus_encoder_set_bitrate(OpusEncoder *encoder, opus_int32 bitrate);

/// OPUS_GET_BITRATE.
int copus_encoder_get_bitrate(OpusEncoder *encoder, opus_int32 *bitrate);

/// OPUS_SET_INBAND_FEC (0 = off, 1 = on).
int copus_encoder_set_inband_fec(OpusEncoder *encoder, int enabled);

/// OPUS_SET_PACKET_LOSS_PERC (0-100).
int copus_encoder_set_packet_loss_perc(OpusEncoder *encoder, int percent);

/// OPUS_SET_COMPLEXITY (0-10).
int copus_encoder_set_complexity(OpusEncoder *encoder, int complexity);

/// OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE).
int copus_encoder_set_signal_voice(OpusEncoder *encoder);

/// OPUS_SET_DTX (0 = off, 1 = on).
int copus_encoder_set_dtx(OpusEncoder *encoder, int enabled);

/// OPUS_RESET_STATE on an encoder.
int copus_encoder_reset(OpusEncoder *encoder);

/// OPUS_RESET_STATE on a decoder.
int copus_decoder_reset(OpusDecoder *decoder);

/// OPUS_GET_LAST_PACKET_DURATION of a decoder (samples per channel).
int copus_decoder_get_last_packet_duration(OpusDecoder *decoder, opus_int32 *samples);

#ifdef __cplusplus
}
#endif

#endif /* COPUS_SHIM_H */
