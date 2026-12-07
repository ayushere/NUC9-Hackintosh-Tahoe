/** @file
  Host test for TurboRatioTable.c. Run Test/run.sh.

  Copyright (c) 2026, d3vl0pr. All rights reserved.<BR>
  SPDX-License-Identifier: BSD-3-Clause
**/

#include <stdio.h>
#include <string.h>

#include "../TurboRatioTable.h"

UINT64
EFIAPI
LShiftU64 (
  IN UINT64  Operand,
  IN UINTN   Count
  )
{
  return Operand << Count;
}

STATIC int  mFailed;

#define CHECK(Cond)                                          \
  do {                                                       \
    if (!(Cond)) {                                           \
      printf ("FAIL %s:%d: %s\n", __FILE__, __LINE__, #Cond); \
      ++mFailed;                                             \
    }                                                        \
  } while (0)

//
// Live values from the i9-9980HK NUC9.
//
#define PI     (BIT28 | (8ULL << 40) | (24ULL << 8))
#define FLEX   0xF0000ULL
#define STOCK  0x2A2C2D2E2F303132ULL
#define CAP    4  // explicit ratios= cap above current 1-core ratio

int
main (
  void
  )
{
  UINT8        R[TRL_GROUPS];
  UINT8        Ring;
  UINT64       New;
  CONST CHAR8  *Reason;

  //
  // Parsing.
  //
  CHECK (TrlParseRatios (L"50,50,50,50,46,45,44,42", TRL_GROUPS, R));
  CHECK (R[0] == 50 && R[3] == 50 && R[4] == 46 && R[7] == 42);
  CHECK (TrlParseRatios (L"1,2,3,4,5,6,7,255", TRL_GROUPS, R));
  CHECK (R[7] == 255);
  CHECK (!TrlParseRatios (L"", TRL_GROUPS, R));
  CHECK (!TrlParseRatios (L"50,50,50,50,46,45,44", TRL_GROUPS, R));        // 7 values
  CHECK (!TrlParseRatios (L"50,50,50,50,46,45,44,42,41", TRL_GROUPS, R));  // 9 values
  CHECK (!TrlParseRatios (L"50,50,50,50,46,45,44,42,", TRL_GROUPS, R));    // trailing comma
  CHECK (!TrlParseRatios (L",50,50,50,46,45,44,42", TRL_GROUPS, R));
  CHECK (!TrlParseRatios (L"50,,50,50,46,45,44,42", TRL_GROUPS, R));
  CHECK (!TrlParseRatios (L"50,50,50,50,46,45,44,256", TRL_GROUPS, R));    // > 255
  CHECK (!TrlParseRatios (L"50,50,50,50,46,45,44,0042", TRL_GROUPS, R));   // 4 digits
  CHECK (!TrlParseRatios (L"50,50,50,50,46,45,44,-1", TRL_GROUPS, R));
  CHECK (!TrlParseRatios (L"50 50,50,50,46,45,44,42", TRL_GROUPS, R));
  CHECK (!TrlParseRatios (L"0x32,50,50,50,46,45,44,42", TRL_GROUPS, R));

  //
  // Validation with the live MSR values: default table applies.
  //
  TrlParseRatios (L"50,50,50,50,46,45,44,42", TRL_GROUPS, R);
  New    = 0;
  Reason = TrlValidate (PI, FLEX, STOCK, R, CAP, &New);
  CHECK (Reason == NULL);
  CHECK (New == 0x2A2C2D2E32323232ULL);

  //
  // Stock table round-trips unchanged.
  //
  TrlParseRatios (L"50,49,48,47,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) == NULL && New == STOCK);

  //
  // Upper bytes outside the groups would be preserved (none on CFL, mask covers all 8).
  //
  TrlParseRatios (L"50,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, 0x0000000000000032ULL, R, CAP, &New) == NULL && New == 0x2A2C2D2E32323232ULL);

  //
  // Refusals.
  //
  New = 0x1234;
  CHECK (TrlValidate (PI & ~(UINT64)BIT28, FLEX, STOCK, R, CAP, &New) != NULL);
  CHECK (New == 0x1234);                                                  // untouched on failure
  CHECK (TrlValidate (PI, FLEX | BIT20, STOCK, R, CAP, &New) != NULL);         // OC lock
  TrlParseRatios (L"50,50,50,50,46,45,44,7", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) != NULL);                 // below max-efficiency 8
  TrlParseRatios (L"50,50,50,50,46,45,44,8", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) == NULL);                 // equal is allowed
  TrlParseRatios (L"50,50,50,50,46,45,46,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) != NULL);                 // increases
  TrlParseRatios (L"0,0,0,0,0,0,0,0", TRL_GROUPS, R);
  CHECK (TrlValidate (PI & ~(0xFFULL << 40), FLEX, STOCK, R, CAP, &New) != NULL); // zero

  //
  // OC bins: 0 bins caps at stock 1-core 50; 2 bins allows 52; 7 is unlimited.
  //
  TrlParseRatios (L"51,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, 0, STOCK, R, CAP, &New) != NULL);
  CHECK (TrlValidate (PI, 2ULL << 17, STOCK, R, CAP, &New) == NULL);
  TrlParseRatios (L"53,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, 2ULL << 17, STOCK, R, CAP, &New) != NULL);
  TrlParseRatios (L"54,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) == NULL);   // bins 7: up to +4
  TrlParseRatios (L"55,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) != NULL);   // sanity cap
  TrlParseRatios (L"255,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, CAP, &New) != NULL);

  //
  // Built-in default (cap 0): applies on the 9980HK, refused on a 6700K (1-core 42)
  // or an 8700K (1-core 47) even with unlimited bins.
  //
  TrlParseRatios (L"50,50,50,50,46,45,44,42", TRL_GROUPS, R);
  CHECK (TrlValidate (PI, FLEX, STOCK, R, 0, &New) == NULL && New == 0x2A2C2D2E32323232ULL);
  CHECK (TrlValidate (PI, FLEX, 0x2A2A2A2A2A2A2A2AULL, R, 0, &New) != NULL);
  CHECK (TrlValidate (PI, FLEX, 0x2B2B2C2C2D2E2F2FULL, R, 0, &New) != NULL);

  //
  // CPU allow-list.
  //
  CHECK (TrlIsSupportedCpu (0x906ED));   // i9-9980HK
  CHECK (TrlIsSupportedCpu (0x806EC));   // Whiskey/Comet Lake U
  CHECK (TrlIsSupportedCpu (0xA0655));   // Comet Lake H
  CHECK (!TrlIsSupportedCpu (0x306C3));  // Haswell
  CHECK (!TrlIsSupportedCpu (0x50654));  // Skylake-SP
  CHECK (!TrlIsSupportedCpu (0x90672));  // Alder Lake
  CHECK (!TrlIsSupportedCpu (0xA0F11));  // AMD-style family 0x19 signature

  //
  // ring=<n>: single value through the same parser.
  //
  CHECK (TrlParseRatios (L"47", 1, &Ring) && Ring == 47);
  CHECK (!TrlParseRatios (L"", 1, &Ring));
  CHECK (!TrlParseRatios (L"47,48", 1, &Ring));
  CHECK (!TrlParseRatios (L"max", 1, &Ring));
  CHECK (!TrlParseRatios (L"0x2F", 1, &Ring));

  //
  // Ring validation. 0x620 = 0x082B (min 8, max 43, as Linux uncore-frequency reported on
  // the NUC9), 1-core 50. Bits outside 6:0 must survive.
  //
  New = 0x1234;
  CHECK (TrlValidateRing (0x082B, 50, 47, &New) == NULL && New == 0x082F);
  CHECK (TrlValidateRing (0x082B, 50, 50, &New) == NULL && New == 0x0832);    // equal to 1-core ok
  CHECK (TrlValidateRing (0x082B, 50, 8, &New) == NULL && New == 0x0808);     // equal to min ok
  CHECK (TrlValidateRing (0xFFFFFFFFFFFF88ABULL, 50, 47, &New) == NULL && New == 0xFFFFFFFFFFFF88AFULL);
  New = 0x1234;
  CHECK (TrlValidateRing (0x082B, 50, 43, &New) != NULL && New == 0x1234);    // already set, untouched
  CHECK (TrlValidateRing (0x082B, 50, 51, &New) != NULL);                     // above 1-core
  CHECK (TrlValidateRing (0x082B, 50, 7, &New) != NULL);                      // below min
  CHECK (TrlValidateRing (0x082B, 50, 0, &New) != NULL);                      // zero
  CHECK (TrlValidateRing (0x082B, 200, 128, &New) != NULL);                   // 7-bit field
  CHECK (TrlValidateRing (0x082B, 0, 47, &New) != NULL);                      // 0x1AD read as 0
  CHECK (New == 0x1234);

  //
  // ring=pin: min := max, rest kept.
  //
  CHECK (TrlPinRing (0x082B, &New) == NULL && New == 0x2B2B);
  CHECK (TrlPinRing (0xFFFFFFFFFFFF88ABULL, &New) == NULL && New == 0xFFFFFFFFFFFFABABULL);
  CHECK (TrlPinRing (0x3008, &New) == NULL && New == 0x0808);  // min above max: min lowered to max
  New = 0x1234;
  CHECK (TrlPinRing (0x2B2B, &New) != NULL);                   // already pinned
  CHECK (TrlPinRing (0x0800, &New) != NULL);                   // max 0
  CHECK (New == 0x1234);

  printf (mFailed == 0 ? "PASS\n" : "%d FAILED\n", mFailed);
  return mFailed != 0;
}
