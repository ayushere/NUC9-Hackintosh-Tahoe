/** @file
  Pure turbo ratio table parsing and validation (no hardware access).

  Copyright (c) 2026, d3vl0pr. All rights reserved.<BR>
  SPDX-License-Identifier: BSD-3-Clause
**/

#ifndef TURBO_RATIO_TABLE_H
#define TURBO_RATIO_TABLE_H

#include <Base.h>

//
// Number of active-core groups in MSR_TURBO_RATIO_LIMIT, one byte each.
//
#define TRL_GROUPS  8

/**
  Check CPUID leaf 1 EAX against the models whose MSR 0x1AD holds 8 one-byte
  ratios for 1..8 active cores (Skylake-derived client parts).

  @param[in] Signature  CPUID leaf 1 EAX.

  @retval TRUE  when the model is known.
**/
BOOLEAN
TrlIsSupportedCpu (
  IN UINT32  Signature
  );

/**
  Parse a list of exactly Count decimal ratios (0-255) separated by commas,
  e.g. "50,50,50,50,46,45,44,42", or "47" with Count 1. Nothing else is accepted.

  @param[in]  String  NUL-terminated UTF-16 string.
  @param[in]  Count   Number of ratios expected.
  @param[out] Ratios  Count ratios, 1-core first.

  @retval TRUE  on success.
**/
BOOLEAN
TrlParseRatios (
  IN  CONST CHAR16  *String,
  IN  UINT32        Count,
  OUT UINT8         *Ratios
  );

/**
  Validate Ratios against the current MSR state and build the new
  MSR_TURBO_RATIO_LIMIT value.

  @param[in]  PlatformInfo  MSR 0xCE (MSR_PLATFORM_INFO).
  @param[in]  FlexRatio     MSR 0x194 (MSR_FLEX_RATIO).
  @param[in]  CurrentLimit  MSR 0x1AD (MSR_TURBO_RATIO_LIMIT).
  @param[in]  Ratios        TRL_GROUPS ratios, 1-core first.
  @param[in]  MaxAboveCurrent  No ratio may exceed the current 1-core ratio
                               by more than this, whatever the OC bins allow.
  @param[out] NewLimit      Value to write, set only on success.

  @retval NULL   the table is safe to write.
  @retval other  static ASCII reason why it is not.
**/
CONST CHAR8 *
TrlValidate (
  IN  UINT64       PlatformInfo,
  IN  UINT64       FlexRatio,
  IN  UINT64       CurrentLimit,
  IN  CONST UINT8  *Ratios,
  IN  UINT32       MaxAboveCurrent,
  OUT UINT64       *NewLimit
  );

/**
  Validate a requested max ring ratio and build the new MSR 0x620 value
  (bits 6:0 MAX_RATIO replaced, everything else, MIN_RATIO 14:8 included, kept).

  shortcut: Coffee Lake has no documented readable fused ring max, so the cap is
  the current 1-core turbo ratio; use a fused-max source if Intel documents one.

  @param[in]  RingLimit  MSR 0x620 (MSR_RING_RATIO_LIMIT).
  @param[in]  OneCore    Current 1-core turbo ratio, MSR 0x1AD bits 7:0.
  @param[in]  Ring       Requested max ring ratio.
  @param[out] NewLimit   Value to write, set only on success.

  @retval NULL   write NewLimit.
  @retval other  static ASCII reason not to write.
**/
CONST CHAR8 *
TrlValidateRing (
  IN  UINT64  RingLimit,
  IN  UINT8   OneCore,
  IN  UINT8   Ring,
  OUT UINT64  *NewLimit
  );

/**
  Build the MSR 0x620 value with MIN_RATIO (bits 14:8) set to the current
  MAX_RATIO (bits 6:0), which fixes the ring at its max. Other bits are kept.

  @param[in]  RingLimit  MSR 0x620 (MSR_RING_RATIO_LIMIT).
  @param[out] NewLimit   Value to write, set only on success.

  @retval NULL   write NewLimit.
  @retval other  static ASCII reason not to write.
**/
CONST CHAR8 *
TrlPinRing (
  IN  UINT64  RingLimit,
  OUT UINT64  *NewLimit
  );

#endif // TURBO_RATIO_TABLE_H
