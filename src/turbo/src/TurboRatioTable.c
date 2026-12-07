/** @file
  Pure turbo ratio table parsing and validation (no hardware access).

  Copyright (c) 2026, d3vl0pr. All rights reserved.<BR>
  SPDX-License-Identifier: BSD-3-Clause
**/

#include <Base.h>
#include <Library/BaseLib.h>

#include "TurboRatioTable.h"

//
// MSR_PLATFORM_INFO (0xCE) fields.
//
#define TRL_PI_PROGRAMMABLE_TURBO  BIT28
#define TRL_PI_MAX_EFF_SHIFT       40

//
// MSR_FLEX_RATIO (0x194) fields.
//
#define TRL_FR_OC_BINS_SHIFT  17
#define TRL_FR_OC_BINS_MASK   0x7U
#define TRL_FR_OC_LOCK        BIT20
#define TRL_FR_OC_UNLIMITED   7U

//
// MSR_RING_RATIO_LIMIT (0x620): MAX_RATIO bits 6:0, MIN_RATIO bits 14:8.
// Intel SDM Vol. 4, 6th gen+ Core MSR table; MdePkg SkylakeMsr.h MSR_SKYLAKE_RING_RATIO_LIMIT.
//
#define TRL_RING_RATIO_MASK   0x7FU
#define TRL_RING_MIN_SHIFT    8

BOOLEAN
TrlIsSupportedCpu (
  IN UINT32  Signature
  )
{
  UINT32  Family;
  UINT32  Model;

  Family = (Signature >> 8) & 0xFU;
  Model  = ((Signature >> 4) & 0xFU) | ((Signature >> 12) & 0xF0U);

  if (Family != 6) {
    return FALSE;
  }

  //
  // Skylake, Kaby Lake, Coffee Lake, Whiskey Lake, Amber Lake, Comet Lake client.
  // shortcut: other generations use other 0x1AD layouts, add them only after checking the SDM.
  //
  switch (Model) {
    case 0x4E:
    case 0x5E:
    case 0x8E:
    case 0x9E:
    case 0xA5:
    case 0xA6:
      return TRUE;
    default:
      return FALSE;
  }
}

BOOLEAN
TrlParseRatios (
  IN  CONST CHAR16  *String,
  IN  UINT32        Count,
  OUT UINT8         *Ratios
  )
{
  UINT32  Index;
  UINT32  Value;
  UINT32  Digits;

  for (Index = 0; Index < Count; ++Index) {
    Value  = 0;
    Digits = 0;
    while (*String >= L'0' && *String <= L'9') {
      Value = Value * 10 + (*String - L'0');
      ++String;
      //
      // Three digits keep Value far from overflow; range is checked below.
      //
      if (++Digits > 3) {
        return FALSE;
      }
    }

    if ((Digits == 0) || (Value > MAX_UINT8)) {
      return FALSE;
    }

    Ratios[Index] = (UINT8)Value;

    if (Index + 1 < Count) {
      if (*String != L',') {
        return FALSE;
      }

      ++String;
    }
  }

  return *String == L'\0';
}

CONST CHAR8 *
TrlValidate (
  IN  UINT64       PlatformInfo,
  IN  UINT64       FlexRatio,
  IN  UINT64       CurrentLimit,
  IN  CONST UINT8  *Ratios,
  IN  UINT32       MaxAboveCurrent,
  OUT UINT64       *NewLimit
  )
{
  UINT32  Index;
  UINT32  MinRatio;
  UINT32  MaxRatio;
  UINT32  Bins;
  UINT64  Value;

  if ((PlatformInfo & TRL_PI_PROGRAMMABLE_TURBO) == 0) {
    return "programmable turbo ratios disabled (0xCE bit 28 clear)";
  }

  if ((FlexRatio & TRL_FR_OC_LOCK) != 0) {
    return "overclocking locked (0x194 bit 20 set)";
  }

  MinRatio = (UINT32)(PlatformInfo >> TRL_PI_MAX_EFF_SHIFT) & 0xFFU;
  Bins     = (UINT32)(FlexRatio >> TRL_FR_OC_BINS_SHIFT) & TRL_FR_OC_BINS_MASK;
  if (Bins == TRL_FR_OC_UNLIMITED) {
    MaxRatio = MAX_UINT8;
  } else {
    //
    // Current 1-core ratio is the fused (or BIOS-set) limit the bins add to.
    // If 0x1AD survived a warm reset this is the programmed value; moot when bins = 7.
    //
    MaxRatio = (UINT32)(CurrentLimit & 0xFFU) + Bins;
  }

  //
  // Sanity cap even with unlimited bins: a typo like 90 must not reach the CPU.
  //
  MaxRatio = MIN (MaxRatio, (UINT32)(CurrentLimit & 0xFFU) + MaxAboveCurrent);

  Value = CurrentLimit;
  for (Index = 0; Index < TRL_GROUPS; ++Index) {
    if (Ratios[Index] == 0) {
      return "zero ratio";
    }

    if (Ratios[Index] < MinRatio) {
      return "ratio below max-efficiency ratio";
    }

    if (Ratios[Index] > MaxRatio) {
      return "ratio above overclocking limit";
    }

    if ((Index > 0) && (Ratios[Index] > Ratios[Index - 1])) {
      return "ratios increase with active core count";
    }

    Value &= ~LShiftU64 (0xFF, Index * 8);
    Value |= LShiftU64 (Ratios[Index], Index * 8);
  }

  *NewLimit = Value;
  return NULL;
}

CONST CHAR8 *
TrlValidateRing (
  IN  UINT64  RingLimit,
  IN  UINT8   OneCore,
  IN  UINT8   Ring,
  OUT UINT64  *NewLimit
  )
{
  if (Ring == 0) {
    return "zero ratio";
  }

  if ((Ring > OneCore) || (Ring > TRL_RING_RATIO_MASK)) {
    return "above 1-core turbo ratio";
  }

  if (Ring < ((RingLimit >> TRL_RING_MIN_SHIFT) & TRL_RING_RATIO_MASK)) {
    return "below current min ring ratio";
  }

  if (Ring == (RingLimit & TRL_RING_RATIO_MASK)) {
    return "already set";
  }

  *NewLimit = (RingLimit & ~(UINT64)TRL_RING_RATIO_MASK) | Ring;
  return NULL;
}

CONST CHAR8 *
TrlPinRing (
  IN  UINT64  RingLimit,
  OUT UINT64  *NewLimit
  )
{
  UINT64  Max;

  Max = RingLimit & TRL_RING_RATIO_MASK;
  if (Max == 0) {
    return "max ring ratio is 0";
  }

  if (((RingLimit >> TRL_RING_MIN_SHIFT) & TRL_RING_RATIO_MASK) == Max) {
    return "already set";
  }

  *NewLimit = (RingLimit & ~LShiftU64 (TRL_RING_RATIO_MASK, TRL_RING_MIN_SHIFT)) | LShiftU64 (Max, TRL_RING_MIN_SHIFT);
  return NULL;
}
