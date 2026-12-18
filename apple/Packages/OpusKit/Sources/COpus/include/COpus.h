// Umbrella header of the COpus module: the public libopus API plus a small shim.
//
// libopus' public headers live in ../upstream/include (fetched by
// scripts/fetch-libopus.sh, not checked in). They are included by relative
// path so that Swift clients of this module do not need an extra header
// search path.
#ifndef COPUS_H
#define COPUS_H

#include "../upstream/include/opus_types.h"
#include "../upstream/include/opus_defines.h"
#include "../upstream/include/opus.h"

#include "copus_shim.h"

#endif /* COPUS_H */
